# encoding: UTF-8
require 'sketchup.rb'

module GD
  module Tools
    # Split body: bir nesneyi ikiye (ya da kesicinin içi / dışı olarak)
    # ayırır, her parça kendi grubunda ve kesilen yerleri kapalı olur.
    #  - Nesne + yüzey (gruplanmamış düz yüzey ya da yalnız düz yüzeyden
    #    oluşan grup): yüzeyin düzlemi sonsuz uzatılıp nesne ikiye bölünür.
    #  - Nesne + başka bir nesne: kesicinin içinde kalan parça ile dışında
    #    kalan parça ayrılır.
    # Nesnelerin katı (solid) olması gerekmez; Boolean çekirdeği kullanılır.
    module Split
      B = GD::Tools::Bool

      def self.objs(sel)
        sel.select { |e| B.solid_like?(e) }
      end

      # Yalnızca aynı düzlemdeki yüzlerden oluşan grup / bileşen mi?
      def self.flat_plane(inst)
        faces = inst.definition.entities.grep(Sketchup::Face)
        return nil if faces.empty?
        pl = faces[0].plane
        ok = faces.all? do |f|
          f.vertices.all? { |v| v.position.distance_to_plane(pl).to_f < 0.001 }
        end
        return nil unless ok
        f = faces[0]
        tr = inst.transformation
        p = f.vertices[0].position.transform(tr)
        n = f.normal.transform(tr)
        n.normalize!
        [p, n]
      end

      # Seçimi çözümle: [hedef, :plane, [nokta, normal], kesici] ya da hata metni
      def self.parse(sel)
        os = objs(sel)
        faces = sel.grep(Sketchup::Face)
        others = sel.reject { |e| B.solid_like?(e) || e.is_a?(Sketchup::Face) || e.is_a?(Sketchup::Edge) }
        return 'Hiçbir şey seçili değil.' if sel.empty?
        return 'Seçimde grup / bileşen ya da yüzey dışında nesneler var.' unless others.empty?

        if !faces.empty?
          return 'Bölünecek nesne yok: bir grup ya da bileşen ile birlikte kesme yüzeyini seçin.' if os.empty?
          return "#{os.length} nesne seçili; bir seferde tek nesne bölünür." if os.length > 1
          f = faces[0]
          pl = f.plane
          return 'Seçilen kesme yüzeyleri aynı düzlemde değil; tek bir düz yüzey seçin.' unless faces.all? { |g| g.vertices.all? { |v| v.position.distance_to_plane(pl).to_f < 0.001 } }
          return [os[0], :plane, [f.vertices[0].position, f.normal], faces]
        end

        return 'Tek nesne seçili. Bölmek için bir kesme yüzeyi ya da kesici nesne de seçin.' if os.length == 1
        return "#{os.length} nesne seçili. Bölünecek nesneyi ve tek bir kesiciyi (yüzey ya da nesne) seçin." if os.length > 2
        a, b = os
        pa = flat_plane(a)
        pb = flat_plane(b)
        return 'İki nesne de düz yüzey; bölünecek bir hacim yok.' if pa && pb
        return [a, :plane, pb, [b]] if pb
        return [b, :plane, pa, [a]] if pa
        # İki gövde: kaplama kutusu hacmi büyük olan bölünür, küçük olan kesicidir
        target, cutter = os.sort_by { |o| bb = o.bounds; -(bb.width.to_f * bb.height.to_f * bb.depth.to_f) }
        [target, :body, nil, [cutter]]
      end

      # Düzlemin normal tarafını kaplayan, hedefi aşan geçici kutu
      def self.half_space(ents, target, p, n)
        bb = target.bounds
        l = bb.diagonal.to_f * 2.0 + 10.0
        c = bb.center
        c = c.project_to_plane([p, n])
        u = n.axes[0]
        v = n.axes[1]
        h = l / 2.0
        pts = [[-h, -h], [h, -h], [h, h], [-h, h]].map { |x, y| c.offset(u, x).offset(v, y) }
        g = ents.add_group
        f = g.entities.add_face(pts)
        f.reverse! if f.normal.dot(n) < 0
        f.pushpull(l)
        g
      end

      def self.copy_props(res, target, suffix)
        res.name = target.name.to_s.empty? ? '' : "#{target.name} #{suffix}"
        res.layer = target.layer
        res.material = target.material if target.material
      end

      def self.run(target, mode, plane, cutters)
        model = Sketchup.active_model
        ents = model.active_entities
        t0 = Time.now
        parts = []
        model.start_operation('GD Tools: Böl (Split)', true)
        begin
          tool = mode == :plane ? half_space(ents, target, plane[0], plane[1]) : cutters[0]
          [:intersect, :subtract].each_with_index do |op, i|
            Sketchup.status_text = "Böl: #{i + 1}/2 parça hazırlanıyor..."
            ga = B.flat_copy(ents, target)
            gb = B.flat_copy(ents, tool)
            # Kesilen yerdeki kapak her iki parçada da nesnenin rengini alsın
            gb.entities.grep(Sketchup::Face).each { |f| f.material = nil; f.back_material = nil }
            res, = B.step(ents, ga, gb, op)
            if res.entities.grep(Sketchup::Face).empty?
              res.erase!
            else
              parts << res
            end
          end
          tool.erase! if mode == :plane && tool.valid?
          # Düzlemle bölmede kesme yüzeyi yalnızca bir yardımcıdır: kesilen
          # yerde kapakla çakışıp kalmasın diye silinir
          if mode == :plane
            edges = cutters.grep(Sketchup::Face).flat_map(&:edges).uniq
            cutters.each { |x| x.erase! if x.valid? }
            loose = edges.select { |e| e.valid? && e.faces.empty? }
            ents.erase_entities(loose) unless loose.empty?
          end
          if parts.length < 2
            model.abort_operation
            UI.messagebox(mode == :plane ? "Kesme düzlemi nesneyi kesmiyor; bölünecek bir şey yok.\nİşlem geri alındı." :
                                           "Kesici nesneyle bölünecek nesne kesişmiyor (ya da biri tamamen diğerinin içinde).\nİşlem geri alındı.")
            return
          end
          parts.each_with_index { |r, i| copy_props(r, target, "(#{i + 1})") }
          target.erase! if target.valid?
          model.commit_operation
        rescue => e
          model.abort_operation
          UI.messagebox("Bölme başarısız oldu, işlem geri alındı:\n#{e.message}")
          return
        ensure
          Sketchup.status_text = ''
        end
        model.selection.clear
        model.selection.add(parts)

        solid = parts.count(&:manifold?)
        msg  = "Bölme tamamlandı (#{(Time.now - t0).round(1)} sn): nesne 2 ayrı gruba ayrıldı.\n"
        msg += "• Kapalı katı olan parça: #{solid}/2#{solid < 2 ? ' (girdi açık olduğu için olabilir)' : ''}\n"
        msg += "\nCtrl+Z ile tek adımda geri alınır."
        msg = msg.sub("\n\nCtrl", "\n• Kesme yüzeyi silindi\n\nCtrl") if mode == :plane
        live = cutters.select(&:valid?)
        return UI.messagebox(msg) if live.empty?
        ans = UI.messagebox("#{msg}\n\nKesici nesne silinsin mi?\n\nEvet: silinir    Hayır: yerinde kalır", MB_YESNO)
        return unless ans == IDYES
        model.start_operation('GD Tools: Kesiciyi sil', true, false, true)
        edges = live.grep(Sketchup::Face).flat_map(&:edges)
        live.each { |x| x.erase! if x.valid? }
        loose = edges.uniq.select { |e| e.valid? && e.faces.empty? }
        ents.erase_entities(loose) unless loose.empty?
        model.commit_operation
      end

      def self.start
        r = parse(Sketchup.active_model.selection.to_a)
        if r.is_a?(String)
          UI.messagebox("#{r}\n\nBölmek için:\n" \
                        "• Nesne + düz bir yüzey: yüzeyin düzlemiyle ikiye böler\n" \
                        "• Nesne + kesici nesne: kesicinin içinde ve dışında kalan parçaları ayırır\n\n" \
                        'Nesnelerin katı (solid) olması gerekmez. Gruplanmamış çizimleri önce gruplayın.')
          return
        end
        GD::Tools.later { run(*r) }
      end
    end
  end
end
