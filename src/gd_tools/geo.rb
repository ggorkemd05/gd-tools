# encoding: UTF-8
# Saf geometri yardımcıları (SketchUp'a bağımlı değil, test edilebilir).
# Noktalar [x, y, z] dizileri, birimler inç.

module GD
  module Tools
    module Geo
      module_function

      def cross2(a, b, p)
        (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0])
      end

      def area2(poly)
        s = 0.0
        poly.each_with_index do |p, i|
          q = poly[(i + 1) % poly.length]
          s += p[0] * q[1] - q[0] * p[1]
        end
        s / 2.0
      end

      def ccw(tri)
        area2(tri) < 0 ? tri.reverse : tri
      end

      # Konveks bir çokgeni (2B) saat yönünün tersindeki bir üçgenle kırpar
      # (Sutherland–Hodgman).
      def clip(poly, tri)
        out = poly
        3.times do |i|
          a = tri[i]
          b = tri[(i + 1) % 3]
          inp = out
          out = []
          break if inp.empty?
          n = inp.length
          inp.each_with_index do |p, j|
            q  = inp[(j + 1) % n]
            sp = cross2(a, b, p)
            sq = cross2(a, b, q)
            pin = sp >= -1e-9
            qin = sq >= -1e-9
            if pin
              out << p
              out << lerp(p, q, sp.to_f / (sp - sq)) unless qin
            elsif qin
              out << lerp(p, q, sp.to_f / (sp - sq))
            end
          end
        end
        out
      end

      def lerp(p, q, t)
        [p[0] + (q[0] - p[0]) * t, p[1] + (q[1] - p[1]) * t]
      end

      # Arazi üçgeninin düzleminde (x, y) noktasının z değeri
      def plane_of(t)
        p0, p1, p2 = t
        ux = p1[0] - p0[0]; uy = p1[1] - p0[1]; uz = p1[2] - p0[2]
        vx = p2[0] - p0[0]; vy = p2[1] - p0[1]; vz = p2[2] - p0[2]
        nx = uy * vz - uz * vy
        ny = uz * vx - ux * vz
        nz = ux * vy - uy * vx
        [nx, ny, nz, p0]
      end

      def z_at(pl, x, y)
        nx, ny, nz, p0 = pl
        p0[2] - (nx * (x - p0[0]) + ny * (y - p0[1])) / nz
      end

      def inside_tri?(tri, p, eps = 1e-7)
        t = ccw(tri)
        3.times.all? { |i| cross2(t[i], t[(i + 1) % 3], p) >= -eps }
      end

      # Ardışık çok yakın noktaları temizler
      def clean(poly, min_d = 0.005)
        out = []
        poly.each do |p|
          q = out.last
          out << p unless q && (p[0] - q[0]).abs < min_d && (p[1] - q[1]).abs < min_d
        end
        if out.length > 1
          f = out.first; l = out.last
          out.pop if (f[0] - l[0]).abs < min_d && (f[1] - l[1]).abs < min_d
        end
        out
      end

      # 2B ızgara: arazi üçgenlerini hızlı bulmak için
      class TriGrid
        attr_reader :tris

        def initialize(tris)
          @tris = tris
          ext = tris.map { |t| [t.map { |p| p[0] }.minmax.reduce(:-).abs, t.map { |p| p[1] }.minmax.reduce(:-).abs].max }
          avg = ext.empty? ? 1.0 : ext.inject(0.0) { |a, b| a + b } / ext.length
          @c = [avg * 1.5, 1.0].max
          @h = {}
          tris.each_with_index do |t, i|
            each_cell(bbox(t)) { |k| (@h[k] ||= []) << i }
          end
        end

        def bbox(pts)
          xs = pts.map { |p| p[0] }
          ys = pts.map { |p| p[1] }
          [xs.min, ys.min, xs.max, ys.max]
        end

        def each_cell(bb)
          x0 = (bb[0] / @c).floor; y0 = (bb[1] / @c).floor
          x1 = (bb[2] / @c).floor; y1 = (bb[3] / @c).floor
          (x0..x1).each { |i| (y0..y1).each { |j| yield [i, j] } }
        end

        def query(pts)
          res = {}
          each_cell(bbox(pts)) { |k| (@h[k] || []).each { |i| res[i] = true } }
          res.keys
        end
      end

      # Kapalı bir arazinin alt yüzlerini ayıklar: aynı noktada daha yüksek
      # bir üçgen varsa alttakini atar. Dikey üçgenler zaten verilmemeli.
      def top_only(tris)
        grid = TriGrid.new(tris)
        planes = tris.map { |t| plane_of(t) }
        keep = []
        tris.each_with_index do |t, i|
          cx = (t[0][0] + t[1][0] + t[2][0]) / 3.0
          cy = (t[0][1] + t[1][1] + t[2][1]) / 3.0
          zi = z_at(planes[i], cx, cy)
          covered = grid.query([[cx, cy]]).any? do |j|
            j != i && inside_tri?(tris[j], [cx, cy]) && z_at(planes[j], cx, cy) > zi + 0.1
          end
          keep << t unless covered
        end
        keep
      end

      # Bir plan üçgenini (2B) arazi üçgenlerine göre böler ve her parçayı
      # arazi düzlemine oturtur. 3B çokgen listesi döndürür.
      def drape_tri(tri2, grid, planes, offset)
        tri2 = ccw(tri2)
        out = []
        grid.query(tri2).each do |i|
          t = grid.tris[i]
          tt = ccw(t.map { |p| [p[0], p[1]] })
          poly = clean(clip(tri2, tt))
          next if poly.length < 3 || area2(poly).abs < 0.01
          pl = planes[i]
          out << poly.map { |x, y| [x, y, z_at(pl, x, y) + offset] }
        end
        out
      end
    end
  end
end

module GD
  module Tools
    module Geo
      module_function

      # 2B doğru parçasının (p->q) saat yönü tersi üçgen içinde kalan
      # parametre aralığını [t0, t1] döndürür, yoksa nil.
      def seg_in_tri(p, q, tri)
        t0 = 0.0
        t1 = 1.0
        3.times do |i|
          a = tri[i]
          b = tri[(i + 1) % 3]
          sp = cross2(a, b, p).to_f
          sq = cross2(a, b, q).to_f
          d = sq - sp
          if d.abs < 1e-12
            return nil if sp < -1e-9
          else
            t = -sp / d
            if d > 0
              t0 = t if t > t0
            else
              t1 = t if t < t1
            end
          end
          return nil if t0 > t1
        end
        [t0, t1]
      end

      # Bir 2B doğru parçasını arazi üçgenleri boyunca böler ve her parçayı
      # bulunduğu üçgenin düzlemine oturtur: [[tri_index, P3, Q3], ...]
      def drape_segment(p, q, grid, planes, min_len = 0.002)
        len = Math.hypot(q[0] - p[0], q[1] - p[1])
        return [] if len < min_len
        out = []
        grid.query([p, q]).each do |i|
          tri = ccw(grid.tris[i].map { |v| [v[0], v[1]] })
          r = seg_in_tri(p, q, tri)
          next unless r
          t0, t1 = r
          next if (t1 - t0) * len < min_len
          a = [p[0] + (q[0] - p[0]) * t0, p[1] + (q[1] - p[1]) * t0]
          b = [p[0] + (q[0] - p[0]) * t1, p[1] + (q[1] - p[1]) * t1]
          pl = planes[i]
          out << [i, [a[0], a[1], z_at(pl, a[0], a[1])], [b[0], b[1], z_at(pl, b[0], b[1])]]
        end
        out
      end
    end
  end
end
