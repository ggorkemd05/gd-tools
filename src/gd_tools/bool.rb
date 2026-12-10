# encoding: UTF-8
require 'sketchup.rb'

module GD
  module Tools
    # Katı (solid) olması gerekmeyen Boolean işlemleri: Çıkar, Birleştir,
    # Kesişim. SketchUp'ın Solid Tools'undan farklı olarak açık, delik,
    # iç yüzeyli ya da yüzleri ters dönmüş nesnelerde de çalışır.
    #
    # Yöntem:
    #  1) Nesnelerin düzleştirilmiş birer kopyası alınır (iç gruplar patlatılır).
    #  2) Kopyalar birbirleriyle kesiştirilir (Intersect) — yüzler kesişim
    #     çizgilerinden bölünür.
    #  3) Her yüzün iki yanındaki noktalar için "A'nın içi / B'nin içi" ışın
    #     sayımıyla bulunur (BoolCore). İşlemin sonucunda yüzün bir yanı dolu
    #     bir yanı boşsa yüz kalır ve normali boş tarafa çevrilir; değilse
    #     silinir. Böylece çıkarmada kesilen yerde kesicinin yüzeyinden kapak
    #     oluşur, birleştirmede içeride kalan yüzeyler temizlenir.
    #  4) Kalan yüzler tek grupta birleştirilir, boşta / gereksiz çizgiler
    #     temizlenir. Sonuç ana nesnenin adını, etiketini alır.
    module Bool
      BC   = GD::Tools::BoolCore
      PREF = 'GD_Tools_Bool'.freeze
      OFF  = 0.1.mm.to_f # yüzün iki yanındaki test noktalarının uzaklığı

      NAMES = { subtract: 'Çıkar', union: 'Birleştir', intersect: 'Kesişim' }.freeze

      def self.a(p)
        [p.x.to_f, p.y.to_f, p.z.to_f]
      end


      def self.solid_like?(e)
        e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
      end

      # --------------------------------------------------------------
      # Hazırlık: düzleştirilmiş kopya
      # --------------------------------------------------------------
      def self.flat_copy(ents, inst)
        cp = if inst.is_a?(Sketchup::Group)
               inst.copy
             else
               c = ents.add_instance(inst.definition, inst.transformation)
               c.material = inst.material
               c
             end
        g = ents.add_group(cp)
        stack = g.entities.to_a.select { |e| solid_like?(e) }
        until stack.empty?
          x = stack.pop
          next unless x.valid?
          stack.concat(Array(x.explode).select { |e| e.respond_to?(:valid?) && e.valid? && solid_like?(e) })
        end
        g
      end

      # İç bölme yüzeyleri: her kenarı 3 ya da daha fazla yüzeye bağlı
      # (kutunun içini bölen duvar / döşeme gibi). Işın sayımını şaşırtmasın
      # diye içeride/dışarıda testine katılmazlar.
      def self.partitions(g)
        h = {}
        g.entities.grep(Sketchup::Face).each do |f|
          h[f] = true if f.edges.all? { |e| e.faces.length > 2 }
        end
        h
      end

      def self.triangles(g, skip = {})
        tr = g.transformation
        g.entities.grep(Sketchup::Face).reject { |f| skip[f] }.flat_map do |f|
          m = f.mesh(0)
          m.polygons.map { |poly| poly.map { |i| a(m.point_at(i.abs).transform(tr)) } }
        end
      end

      def self.interior_point(f, tr)
        m = f.mesh(0)
        poly = m.polygons.first
        return nil unless poly
        pts = poly.map { |i| m.point_at(i.abs).transform(tr) }
        Geom::Point3d.new(pts.sum { |p| p.x.to_f } / 3.0, pts.sum { |p| p.y.to_f } / 3.0, pts.sum { |p| p.z.to_f } / 3.0)
      end

      # Çizgiyi konumundan tanıyan anahtar (patlatma sonrası da aynı kalır)
      def self.ekey(e, tr)
        [e.start.position, e.end.position].map { |p| a(p.transform(tr)).map { |v| (v * 1000).round } }.sort
      end

      def self.ekeys(g)
        tr = g.transformation
        g.entities.grep(Sketchup::Edge).map { |e| ekey(e, tr) }
      end

      # Aynı düzlemde üst üste binen yüzler (kesişim bazen büyük yüzü bölmek
      # yerine iç bölgeyi ayrı bir yüz olarak üstüne bırakır): o düzlemdeki
      # yüzleri silip kenarlardan yeniden kur, böylece doğru parçalara ayrılır.
      def self.fix_overlaps(ents)
        id = Geom::Transformation.new
        clusters = Hash.new { |h, k| h[k] = [] }
        ents.grep(Sketchup::Face).each do |f|
          n = f.normal
          n = n.reverse if n.x < -1e-9 || (n.x.abs <= 1e-9 && (n.y < -1e-9 || (n.y.abs <= 1e-9 && n.z < 0)))
          d = f.vertices[0].position.to_a.zip(n.to_a).sum { |a, b| a.to_f * b }
          key = n.to_a.map { |v| (v * 1000).round } + [(d * 100).round]
          clusters[key] << f
        end
        fixed = 0
        clusters.each_value do |fs|
          next if fs.length < 2
          overlap = fs.any? do |g|
            p = interior_point(g, id)
            p && fs.any? { |f| f != g && f.classify_point(p) == Sketchup::Face::PointInside }
          end
          next unless overlap
          big = fs.max_by(&:area)
          mat = big.material
          bmat = big.back_material
          pl = big.plane
          edges = fs.flat_map(&:edges).uniq
          ents.erase_entities(fs)
          edges.each { |e| e.find_faces if e.valid? }
          edges.select(&:valid?).flat_map(&:faces).uniq.each do |f|
            next unless f.vertices.all? { |v| v.position.distance_to_plane(pl).to_f < 0.001 }
            f.material = mat
            f.back_material = bmat
          end
          fixed += 1
        end
        fixed
      end

      # --------------------------------------------------------------
      # Tek adım: A (op) B  ->  yeni grup
      # --------------------------------------------------------------
      def self.step(ents, ga, gb, op)
        ta = ga.transformation
        tb = gb.transformation
        pre_a = ekeys(ga)
        pre_b = ekeys(gb)
        ga.entities.intersect_with(false, ta, ga.entities, ta, true, [gb])
        gb.entities.intersect_with(false, tb, gb.entities, tb, true, [ga])
        # Kesişimle yeni oluşan çizgiler (yalnızca bunlar ve silinen
        # yüzlerin çizgileri temizlenir; senin çizdiğin çizgilere dokunulmaz)
        fresh = {}
        (ekeys(ga) - pre_a).each { |k| fresh[k] = true }
        (ekeys(gb) - pre_b).each { |k| fresh[k] = true }
        # Aynı düzlemde çakışan yüzlerde kesişim çizgileri yüzü bölmeden
        # boşta kalabilir (ör. kesme düzlemi iç boşluğun tabanıyla aynı
        # yükseklikte): bu yeni çizgilerden yüz oluştur ki parçalar ayrılsın
        [ga, gb].each do |g|
          tr = g.transformation
          g.entities.grep(Sketchup::Edge).each do |e|
            next unless e.valid? && e.faces.empty? && fresh[ekey(e, tr)]
            e.find_faces
          end
          fix_overlaps(g.entities)
        end

        part = partitions(ga).merge(partitions(gb))
        ma = BC::Mesh.new(triangles(ga, part))
        mb = BC::Mesh.new(triangles(gb, part))
        stats = Hash.new(0)
        loose = {}

        [[ga, ma, mb, true], [gb, mb, ma, false]].each do |g, own, oth, from_a|
          tr = g.transformation
          drop = []
          flip = []
          g.entities.grep(Sketchup::Face).each do |f|
            p = interior_point(f, tr)
            next unless p
            n = f.normal.transform(tr)
            next unless n.valid?
            n.normalize!
            pp = a(p.offset(n, OFF))
            pm = a(p.offset(n.reverse, OFF))
            if part[f]
              own_p = own_m = true # sahibinin içini bölen yüzey
            else
              own_p = own.inside?(pp)
              own_m = own.inside?(pm)
            end
            oth_p = oth.inside?(pp, OFF)
            oth_m = oth.inside?(pm, OFF)
            keep, rev = BC.decide(op, from_a, own_p, own_m, oth_p, oth_m)
            if keep
              flip << f if rev
              f.set_attribute('GD_Bool', 'src', from_a ? 'a' : 'b')
              # Çıkarmada kesilen yerdeki kapak, ana nesnenin rengini alsın
              if op == :subtract && !from_a
                f.material = nil
                f.back_material = nil
              end
            else
              drop << f
              f.edges.each { |e| loose[ekey(e, tr)] = true }
            end
          end
          flip.each { |f| f.reverse! if f.valid? }
          g.entities.erase_entities(drop) unless drop.empty?
          stats[:silinen] += drop.length
        end

        # Birleştir ve temizle
        res = ents.add_group([ga, gb])
        res.entities.grep(Sketchup::Group).each(&:explode)
        cleanup(res.entities, fresh, loose, res.transformation)
        [res, stats]
      end

      # Yalnızca işlemin oluşturduğu çizgileri temizler:
      #  - kesişim ya da silinen yüzlerden boşta kalan çizgiler
      #  - aynı düzlemde, aynı malzemedeki iki yüzü ayıran ve kesişimden ya da
      #    silinen bir yüzden gelen, veya iki ayrı nesnenin yüzlerini ayıran
      #    çizgiler (ör. silinen iç bölmenin dış yüzeydeki izi)
      def self.cleanup(ents, fresh, loose, tr)
        free = ents.grep(Sketchup::Edge).select do |e|
          e.faces.empty? && (fresh[ekey(e, tr)] || loose[ekey(e, tr)])
        end
        ents.erase_entities(free) unless free.empty?
        already = {}
        ents.grep(Sketchup::Edge).each { |e| already[e] = true if e.faces.empty? }
        ents.grep(Sketchup::Edge).each do |e|
          next unless e.valid? && e.faces.length == 2
          f1, f2 = e.faces
          next unless f1.normal.samedirection?(f2.normal)
          next unless f2.vertices.all? { |v| v.position.distance_to_plane(f1.plane).to_f < 0.001 }
          next unless f1.material == f2.material && f1.back_material == f2.back_material
          cross = f1.get_attribute('GD_Bool', 'src') != f2.get_attribute('GD_Bool', 'src')
          k = ekey(e, tr)
          next unless cross || fresh[k] || loose[k]
          e.erase!
        end
        # Yüz birleştirmesinden sonra yüzsüz kalan çizgiler (ör. iç karenin
        # kalan kenarları); önceden boşta olan çizgilere dokunulmaz
        orphan = ents.grep(Sketchup::Edge).select { |e| e.faces.empty? && !already[e] }
        ents.erase_entities(orphan) unless orphan.empty?
        ents.grep(Sketchup::Face).each { |f| f.delete_attribute('GD_Bool') }
      end

      # --------------------------------------------------------------
      # Ana işlem
      # --------------------------------------------------------------
      def self.run(op, target, tools)
        model = Sketchup.active_model
        ents = model.active_entities
        name  = target.name
        layer = target.layer
        mat   = target.material
        t0 = Time.now
        total = Hash.new(0)

        model.start_operation("GD Tools: #{NAMES[op]}", true)
        begin
          res = flat_copy(ents, target)
          tools.each_with_index do |tool, i|
            Sketchup.status_text = "#{NAMES[op]}: #{i + 1}/#{tools.length} nesne işleniyor..."
            gb = flat_copy(ents, tool)
            res, st = step(ents, res, gb, op)
            st.each { |k, v| total[k] += v }
          end
          if res.entities.grep(Sketchup::Face).empty?
            model.abort_operation
            UI.messagebox("#{NAMES[op]} sonucu boş çıktı (nesneler kesişmiyor olabilir). İşlem geri alındı.")
            return
          end
          res.name = name
          res.layer = layer
          res.material = mat if mat
          target.erase! if target.valid?
          # Çıkarmada kesici hemen silinmez; sonucu gördükten sonra sorulur
          tools.each { |t| t.erase! if t.valid? } unless op == :subtract
          model.commit_operation
          model.selection.clear
          model.selection.add(res)
        rescue => e
          model.abort_operation
          UI.messagebox("#{NAMES[op]} başarısız oldu, işlem geri alındı:\n#{e.message}")
          return
        ensure
          Sketchup.status_text = ''
        end

        msg  = "#{NAMES[op]} tamamlandı (#{(Time.now - t0).round(1)} sn).\n\n"
        msg += "• Sonuç #{res.manifold? ? 'kapalı bir katı (solid)' : 'katı değil (girdiler açık olduğu için olabilir)'}\n"
        msg += "• #{total[:silinen]} yüzey silindi (kesilen ya da içeride kalan)\n"
        msg += "\nCtrl+Z ile tek adımda geri alınır."
        if op == :subtract
          live = tools.select(&:valid?)
          return UI.messagebox(msg) if live.empty?
          q = live.length == 1 ? 'Kesici nesne silinsin mi?' : "#{live.length} kesici nesne silinsin mi?"
          ans = UI.messagebox("#{msg}\n\n#{q}\n\nEvet: kesici silinir    Hayır: kesici yerinde kalır", MB_YESNO)
          if ans == IDYES
            # Önceki işleme eklenir: tek Ctrl+Z ile kesme ve silme birlikte geri alınır
            model.start_operation('GD Tools: Kesiciyi sil', true, false, true)
            live.each { |t| t.erase! if t.valid? }
            model.commit_operation
          end
        else
          UI.messagebox(msg)
        end
      end

      # --------------------------------------------------------------
      # Başlatma: seçim + (çıkarmada) ana nesneyi tıklatma
      # --------------------------------------------------------------
      def self.objects
        Sketchup.active_model.selection.to_a.select { |e| solid_like?(e) }
      end

      def self.need_two
        UI.messagebox("En az iki grup ya da bileşen seçin.\n\n" \
                      "Nesnelerin katı (solid) olması gerekmez; açık, delik ya da iç yüzeyli nesneler de olur.\n" \
                      'Gruplanmamış çizimleri önce gruplayın.')
      end

      def self.start(op)
        objs = objects
        return need_two if objs.length < 2
        if op == :subtract
          Sketchup.active_model.select_tool(PickTool.new(objs))
        else
          target = objs.max_by { |o| o.bounds.diagonal.to_f }
          GD::Tools.later { run(op, target, objs - [target]) }
        end
      end

      # Çıkarmada hangi nesnenin kesileceğini tıklatarak seçtirir
      class PickTool
        def initialize(objs)
          @objs = objs
          @hover = nil
        end

        def activate
          Sketchup.status_text = 'Çıkar: KESİLECEK (ana) nesneye tıklayın. Diğer seçili nesneler kesici olur. (Esc: iptal)'
        end

        def deactivate(view)
          view.invalidate
        end

        def pick(x, y, view)
          ph = view.pick_helper
          ph.do_pick(x, y)
          path = (ph.path_at(0) rescue nil) || [ph.best_picked]
          Array(path).compact.find { |e| @objs.include?(e) }
        end

        def onMouseMove(_flags, x, y, view)
          h = pick(x, y, view)
          return if h == @hover
          @hover = h
          view.tooltip = h ? "Kesilecek: #{h.name.to_s.empty? ? h.definition.name : h.name}" : ''
          view.invalidate
        end

        def draw(view)
          return unless @hover && @hover.valid?
          bb = @hover.bounds
          pts = (0..7).map { |i| bb.corner(i) }
          view.drawing_color = Sketchup::Color.new(230, 80, 40)
          view.line_width = 3
          [[0, 1], [1, 3], [3, 2], [2, 0], [4, 5], [5, 7], [7, 6], [6, 4], [0, 4], [1, 5], [2, 6], [3, 7]].each do |i, j|
            view.draw(GL_LINES, pts[i], pts[j])
          end
        end

        def onLButtonDown(_flags, x, y, view)
          target = pick(x, y, view)
          return unless target
          objs = @objs
          Sketchup.active_model.select_tool(nil)
          GD::Tools.later { Bool.run(:subtract, target, objs - [target]) }
        end

        def onCancel(_reason, _view)
          Sketchup.status_text = ''
          Sketchup.active_model.select_tool(nil)
        end
      end
    end
  end
end
