# encoding: UTF-8
require 'sketchup.rb'
require 'json'

module GD
  module Tools
    # Sweep: profil yüzey(ler)ini bir yol (bağlı çizgi dizisi, eğri, tek
    # çizgi ya da kapalı döngü) boyunca süpürüp katı üretir (Shapr3D
    # "Sweep", SketchUp Follow Me'nin katı ve grup üreten hali).
    # Her profil noktası yol boyunca paralel ilerler, köşelerde açıortay
    # düzleminde kırılır (gönye), böylece kesit her yerde aynı kalır.
    module Sweep
      PREF = 'GD_Tools_Sweep'.freeze
      TOL = 0.001
      SOFT_COS = Math.cos(25.0 * Math::PI / 180.0)

      def self.key(p)
        [p.x, p.y, p.z].map { |v| (v.to_f * 1000).round }
      end

      # Çizgileri sıralı bir yol noktası dizisine çevir: [noktalar, kapalı?] ya da hata metni
      def self.chain(edges)
        adj = Hash.new { |h, k| h[k] = [] }
        edges.each { |e| adj[e.start] << e; adj[e.end] << e }
        return 'Yol dallanıyor: bir noktada ikiden fazla çizgi birleşiyor. Yol tek parça, dallanmayan bir çizgi dizisi olmalı.' if adj.values.any? { |l| l.length > 2 }
        ends = adj.keys.select { |v| adj[v].length == 1 }
        closed = ends.empty?
        start = closed ? adj.keys.first : ends.first
        verts = [start]
        used = {}
        cur = start
        loop do
          e = adj[cur].find { |x| !used[x] }
          break unless e
          used[e] = true
          cur = e.other_vertex(cur)
          verts << cur
        end
        return 'Yol birbirine bağlı olmayan parçalardan oluşuyor; tek parça bir çizgi dizisi seçin.' if used.length != edges.length
        verts.pop if closed && verts.last == verts.first
        [verts.map(&:position), closed]
      end

      # faces + yol çizgileri: [yüzler, yol noktaları, kapalı?, yol çizgileri] ya da hata metni
      def self.parse_with(faces, path_edges)
        return 'Profil yüzeyi seçilmedi.' if faces.empty?
        return 'Yol seçilmedi.' if path_edges.empty?
        r = chain(path_edges)
        return r if r.is_a?(String)
        pts, closed = r
        # Profile en yakın uçtan başla
        c = faces[0].bounds.center
        unless closed
          pts.reverse! if pts.last.distance(c) < pts.first.distance(c)
        else
          i = (0...pts.length).min_by { |k| pts[k].distance(c) }
          pts = pts.rotate(i)
        end
        # Ardışık çakışık noktaları ayıkla
        pts = pts.each_with_object([]) { |p, a| a << p unless a.last && a.last.distance(p).to_f < TOL }
        return 'Yolun uzunluğu sıfır.' if pts.length < 2
        [faces, pts, closed, path_edges]
      end

      def self.parse(sel)
        faces = sel.grep(Sketchup::Face)
        fedges = faces.flat_map(&:edges)
        path = sel.grep(Sketchup::Edge).reject { |e| fedges.include?(e) }
        return 'Hiçbir şey seçili değil.' if sel.empty?
        parse_with(faces, path)
      end

      def self.line_plane(p, d, q, n)
        den = d.dot(n)
        return p if den.abs < 1e-12
        s = (q - p).dot(n) / den
        p.offset(d, s)
      end

      def self.build(dst, faces, pts, closed)
        m = pts.length
        segs = closed ? m : m - 1
        dirs = (0...segs).map { |k| (pts[(k + 1) % m] - pts[k]).normalize }
        verts = faces.flat_map(&:vertices).uniq

        # Bir noktanın her yol köşesindeki konumu
        rings = {}
        verts.each do |v|
          q = v.position
          if closed
            b0 = (dirs[-1] + dirs[0])
            b0 = b0.valid? && b0.length > 1e-9 ? b0.normalize : dirs[0]
            q = line_plane(q, dirs[0], pts[0], b0)
          end
          ring = [q]
          (1...m).each do |k|
            dp = dirs[k - 1]
            nx = closed || k < m - 1 ? dirs[k % segs] : nil
            nrm = if nx
                    b = dp + nx
                    b.valid? && b.length > 1e-9 ? b.normalize : dp
                  else
                    dp
                  end
            ring << line_plane(ring.last, dp, pts[k], nrm)
          end
          rings[v] = ring
        end
        at = lambda { |v, k| rings[v][closed ? k % m : k] }

        set = {}
        faces.each { |f| set[f] = true }
        sweep = faces.flat_map(&:edges).uniq.select { |e| e.faces.count { |g| set[g] } == 1 }
        made = 0
        sweep.each do |e|
          segs.times do |k|
            q = [at.call(e.start, k), at.call(e.end, k), at.call(e.end, k + 1), at.call(e.start, k + 1)]
            f = (dst.add_face(q) rescue nil)
            if f
              made += 1
            else
              [[q[0], q[1], q[2]], [q[0], q[2], q[3]]].each { |t| made += 1 if (dst.add_face(t) rescue nil) }
            end
          end
        end

        caps = []
        unless closed
          [0, m - 1].each do |k|
            faces.each do |f|
              loops = [f.outer_loop] + f.loops.reject(&:outer?)
              lp = loops.map { |l| l.vertices.map { |v| at.call(v, k) } }
              cf = (dst.add_face(lp[0]) rescue nil)
              next unless cf
              lp[1..-1].each do |hp|
                hf = (dst.add_face(hp) rescue nil)
                hf.erase! if hf && hf.valid? && hf != cf
              end
              caps << cf
            end
          end
        end

        GD::Tools::Shell.orient_outward(dst)
        dst.grep(Sketchup::Edge).each do |e|
          fs = e.faces
          next unless fs.length == 2
          next if fs.any? { |f| caps.include?(f) }
          next unless fs[0].normal.dot(fs[1].normal) > SOFT_COS
          e.soft = true
          e.smooth = true
        end
        made + caps.length
      end

      def self.run(opts, parsed = nil)
        model = Sketchup.active_model
        r = parsed || parse(model.selection.to_a)
        return alert(r) if r.is_a?(String)
        faces, pts, closed, path_edges = r
        model.start_operation('GD Tools: Sweep', true)
        begin
          ents = model.active_entities
          grp = ents.add_group
          if build(grp.entities, faces, pts, closed).zero?
            model.abort_operation
            return UI.messagebox('Süpürülecek yüzey oluşturulamadı.')
          end
          unless opts[:keep]
            edges = faces.flat_map(&:edges).uniq
            ents.erase_entities(faces.select(&:valid?))
            loose = edges.select { |e| e.valid? && e.faces.empty? && !path_edges.include?(e) }
            ents.erase_entities(loose) unless loose.empty?
          end
          model.commit_operation
          model.selection.clear
          model.selection.add(grp)
          solid = grp.manifold? rescue false
          msg  = "Sweep tamamlandı: profil #{pts.length - 1 + (closed ? 1 : 0)} parçalı #{closed ? 'kapalı ' : ''}yol boyunca süpürüldü.\n"
          msg += "• Sonuç yeni bir grup, #{solid ? 'kapalı bir katı' : 'katı değil (yol kendini kesiyor ya da profil açık olabilir)'}\n"
          msg += "\nCtrl+Z ile geri alınır."
          UI.messagebox(msg)
        rescue => e
          model.abort_operation
          UI.messagebox("Sweep başarısız oldu, işlem geri alındı:\n#{e.message}")
        end
      end

      def self.alert(why)
        UI.messagebox("#{why}\n\nSweep için:\n" \
                      "• Profil yüzeyini seçin\n" \
                      "• Shift ile yolu (çizgi, eğri ya da birbirine bağlı çizgiler) de seçin\n\n" \
                      'Yol açık ya da kapalı olabilir; profil yolun başında durmasa da olur.')
        nil
      end

      def self.start(parsed = nil)
        r = parsed || parse(Sketchup.active_model.selection.to_a)
        return alert(r) if r.is_a?(String)
        keep = Sketchup.read_default(PREF, 'keep', false) ? true : false
        n = r[1].length - 1 + (r[2] ? 1 : 0)
        msg = "Profil #{n} parçalı #{r[2] ? 'kapalı ' : ''}yol boyunca süpürülecek; sonuç yeni bir grup olur.\n\n" \
              "Profil yüzeyi korunsun mu?\n\nEvet: profil kalır    Hayır: profil silinir"
        ans = UI.messagebox(msg, MB_YESNOCANCEL)
        return if ans == IDCANCEL
        keep = ans == IDYES
        Sketchup.write_default(PREF, 'keep', keep)
        GD::Tools.later { run({ keep: keep }, r) }
      end
    end
  end
end
