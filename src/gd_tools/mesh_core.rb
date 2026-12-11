# encoding: UTF-8
require 'zlib'

# 3MF dışa aktarma ve baskıya hazırlık kontrolü — SketchUp'tan bağımsız çekirdek.
# Üçgenler [[x,y,z], [x,y,z], [x,y,z]] dizileri (mm).

module GD
  module Tools
    module MeshCore
      module_function

      # Köşeleri birleştir: [köşeler, üçgen indeksleri]; sıfır alanlı üçgenler atılır
      def index(tris, tol = 1e-4)
        map = {}
        verts = []
        faces = []
        dropped = 0
        tris.each do |t|
          ids = t.map do |p|
            k = p.map { |x| (x / tol).round }
            map[k] ||= (verts << p; verts.length - 1)
          end
          if ids.uniq.length < 3 || area2(verts[ids[0]], verts[ids[1]], verts[ids[2]]) < 1e-12
            dropped += 1
            next
          end
          faces << ids
        end
        [verts, faces, dropped]
      end

      def area2(a, b, c)
        u = [b[0] - a[0], b[1] - a[1], b[2] - a[2]]
        v = [c[0] - a[0], c[1] - a[1], c[2] - a[2]]
        x = u[1] * v[2] - u[2] * v[1]
        y = u[2] * v[0] - u[0] * v[2]
        z = u[0] * v[1] - u[1] * v[0]
        Math.sqrt(x * x + y * y + z * z)
      end

      # Ağ analizi: açık kenar, 2'den fazla yüze bağlı kenar, yön tutarsızlığı,
      # hacim (işaretli), parça sayısı, sınır kutusu
      def analyze(tris)
        verts, faces, dropped = index(tris)
        und = Hash.new(0)
        dir = Hash.new(0)
        faces.each do |f|
          3.times do |i|
            a = f[i]
            b = f[(i + 1) % 3]
            und[[a, b].minmax] += 1
            dir[[a, b]] += 1
          end
        end
        free = und.count { |_, c| c == 1 }
        multi = und.count { |_, c| c > 2 }
        # Tutarlı yönde her kenar bir kez a->b, bir kez b->a geçer
        flipped = und.count { |(a, b), c| c == 2 && (dir[[a, b]] != 1 || dir[[b, a]] != 1) }
        vol = 0.0
        faces.each do |f|
          p, q, r = f.map { |i| verts[i] }
          vol += (p[0] * (q[1] * r[2] - q[2] * r[1]) - p[1] * (q[0] * r[2] - q[2] * r[0]) + p[2] * (q[0] * r[1] - q[1] * r[0])) / 6.0
        end
        lo = [Float::INFINITY] * 3
        hi = [-Float::INFINITY] * 3
        verts.each { |v| 3.times { |k| lo[k] = v[k] if v[k] < lo[k]; hi[k] = v[k] if v[k] > hi[k] } }
        size = verts.empty? ? [0, 0, 0] : (0..2).map { |k| hi[k] - lo[k] }
        { verts: verts.length, tris: faces.length, dropped: dropped, free: free, multi: multi,
          flipped: flipped, volume: vol, size: size, shells: shells(faces),
          watertight: free.zero? && multi.zero? && flipped.zero? && !faces.empty? }
      end

      # Bağlı parça sayısı (birleşim-bul)
      def shells(faces)
        par = {}
        find = lambda do |x|
          par[x] ||= x
          par[x] = find.call(par[x]) if par[x] != x
          par[x]
        end
        faces.each { |a, b, c| [b, c].each { |y| ra = find.call(a); rb = find.call(y); par[ra] = rb if ra != rb } }
        faces.flatten.uniq.map { |v| find.call(v) }.uniq.length
      end

      def esc(s)
        s.to_s.gsub('&', '&amp;').gsub('<', '&lt;').gsub('>', '&gt;').gsub('"', '&quot;')
      end

      def num(x)
        format('%.5f', x).sub(/\.?0+\z/, '')
      end

      # objects: [[ad, üçgenler], ...] -> 3MF model XML
      def model_xml(objects)
        out = +%(<?xml version="1.0" encoding="UTF-8"?>\n)
        out << %(<model unit="millimeter" xml:lang="en-US" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02">\n)
        out << %( <metadata name="Application">GD Tools</metadata>\n <resources>\n)
        ids = []
        objects.each_with_index do |(name, tris), i|
          verts, faces, = index(tris)
          next if faces.empty?
          id = i + 1
          ids << id
          out << %(  <object id="#{id}" type="model" name="#{esc(name)}">\n   <mesh>\n    <vertices>\n)
          verts.each { |v| out << %(     <vertex x="#{num(v[0])}" y="#{num(v[1])}" z="#{num(v[2])}"/>\n) }
          out << %(    </vertices>\n    <triangles>\n)
          faces.each { |a, b, c| out << %(     <triangle v1="#{a}" v2="#{b}" v3="#{c}"/>\n) }
          out << %(    </triangles>\n   </mesh>\n  </object>\n)
        end
        out << %( </resources>\n <build>\n)
        ids.each { |id| out << %(  <item objectid="#{id}"/>\n) }
        out << %( </build>\n</model>\n)
        [out, ids.length]
      end

      CONTENT_TYPES = %(<?xml version="1.0" encoding="UTF-8"?>\n<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/></Types>\n).freeze
      RELS = %(<?xml version="1.0" encoding="UTF-8"?>\n<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Target="/3D/3dmodel.model" Id="rel0" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/></Relationships>\n).freeze

      # En basit zip yazıcı (deflate), dış gem gerektirmez
      def zip(path, files)
        body = +''.b
        central = +''.b
        files.each do |name, data|
          data = data.b
          nm = name.b
          crc = Zlib.crc32(data)
          z = Zlib::Deflate.new(Zlib::DEFAULT_COMPRESSION, -Zlib::MAX_WBITS)
          comp = z.deflate(data, Zlib::FINISH)
          z.close
          off = body.bytesize
          body << [0x04034b50, 20, 0x0800, 8, 0, 0x21, crc, comp.bytesize, data.bytesize, nm.bytesize, 0].pack('VvvvvvVVVvv')
          body << nm << comp
          central << [0x02014b50, 20, 20, 0x0800, 8, 0, 0x21, crc, comp.bytesize, data.bytesize,
                      nm.bytesize, 0, 0, 0, 0, 0, off].pack('VvvvvvvVVVvvvvvVV')
          central << nm
        end
        tail = [0x06054b50, 0, 0, files.length, files.length, central.bytesize, body.bytesize, 0].pack('VvvvvVVv')
        File.binwrite(path, body + central + tail)
      end

      def write_3mf(path, objects)
        xml, n = model_xml(objects)
        zip(path, [['[Content_Types].xml', CONTENT_TYPES], ['_rels/.rels', RELS], ['3D/3dmodel.model', xml]])
        n
      end
    end
  end
end
