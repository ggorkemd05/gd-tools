# encoding: UTF-8
# Binaları araziye indir: seçili bina gruplarının her birinin altına
# dikey ışınlar gönderip arazinin yüksekliğini ölçer ve binayı, tabanı
# araziye oturacak kadar aşağı / yukarı kaydırır. Bina şekli değişmez.

module GD
  module Tools
    module Indir
      DOWN = Geom::Vector3d.new(0, 0, -1)

      # İçinde kendi yüzeyi olan en alt seviye grupları (binaları) toplar
      def self.leaf_groups(items, ptr, out)
        items.each do |e|
          next unless e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
          d = e.definition
          if d.entities.grep(Sketchup::Face).empty?
            leaf_groups(d.entities.to_a, ptr * e.transformation, out)
          else
            out << [e, ptr]
          end
        end
        out
      end

      def self.samples(g, wtr)
        pts = g.definition.entities.grep(Sketchup::Edge).flat_map(&:vertices).uniq.map { |v| v.position.transform(wtr) }
        return [nil, []] if pts.empty?
        zmin = pts.map { |p| p.z.to_f }.min
        base = pts.select { |p| (p.z.to_f - zmin).abs < 0.5 }
        cx = base.sum { |p| p.x.to_f } / base.length
        cy = base.sum { |p| p.y.to_f } / base.length
        step = [base.length / 40, 1].max
        s = []
        base.each_with_index do |p, i|
          next unless (i % step).zero?
          # kenara tam denk gelmesin diye merkeze doğru biraz içeri al
          s << [p.x.to_f + (cx - p.x.to_f) * 0.05, p.y.to_f + (cy - p.y.to_f) * 0.05]
        end
        s << [cx, cy]
        [zmin, s]
      end

      # mode: :min  -> en alçak arazi noktasına (bina hiçbir yerde havada kalmaz)
      #       :avg  -> altındaki arazinin ortalamasına
      def self.run(mode = :min)
        model = Sketchup.active_model
        sel = model.selection.to_a
        if sel.empty?
          UI.messagebox("Önce araziye indirilecek binaları (ya da onları içeren grubu) seçin.\n" \
                        'Araziyi seçime dahil etmeyin.')
          return
        end
        blds = leaf_groups(sel, model.edit_transform, [])
        if blds.empty?
          UI.messagebox('Seçimde bina grubu bulunamadı.')
          return
        end

        top = model.bounds.max.z.to_f + 100.m.to_f
        moves = []
        miss = 0
        model.start_operation('Binaları araziye indir', true)
        begin
          # Işınlar binalara çarpmasın diye binaları geçici olarak gizle
          was_hidden = blds.map { |g, _| g.hidden? }
          blds.each { |g, _| g.hidden = true }
          blds.each_with_index do |(g, ptr), i|
            zmin, pts = samples(g, ptr * g.transformation)
            if zmin.nil?
              miss += 1
              next
            end
            hits = pts.map do |x, y|
              r = model.raytest([Geom::Point3d.new(x, y, top), DOWN], true)
              r && r[0].z.to_f
            end.compact
            if hits.empty?
              miss += 1
              next
            end
            target = mode == :avg ? hits.sum / hits.length : hits.min
            dz = target - zmin
            moves << [g, ptr, dz] if dz.abs > 0.01.m.to_f
            Sketchup.status_text = "Arazi ölçülüyor: #{i + 1}/#{blds.length}" if i % 20 == 0
          end
          blds.each_with_index { |(g, _), k| g.hidden = was_hidden[k] }

          moves.each do |g, ptr, dz|
            v = Geom::Vector3d.new(0, 0, dz).transform(ptr.inverse)
            g.transform!(Geom::Transformation.translation(v))
          end
          model.commit_operation
        rescue => err
          model.abort_operation
          Sketchup.status_text = ''
          UI.messagebox("Hata oluştu, işlem geri alındı:\n#{err.message}")
          return
        end
        Sketchup.status_text = ''

        up   = moves.count { |_, _, d| d > 0 }
        down = moves.count { |_, _, d| d < 0 }
        mx   = moves.map { |_, _, d| d.abs }.max || 0
        msg  = "#{moves.length} bina araziye oturtuldu.\n\n"
        msg += "• #{down} bina aşağı indirildi (havada duruyordu)\n"
        msg += "• #{up} bina yukarı alındı (araziye gömülüydü)\n"
        msg += "• En büyük kaydırma: #{mx.to_l}\n"
        msg += "• #{blds.length - moves.length - miss} bina zaten yerindeydi\n"
        msg += "• #{miss} binanın altında arazi bulunamadı, dokunulmadı\n" if miss > 0
        msg += "\nTaban, binanın altındaki en alçak arazi noktasına oturtuldu; eğimli yerlerde " \
               'binanın yüksek tarafı araziye gömülür, hiçbir köşe havada kalmaz.' if mode == :min
        UI.messagebox(msg)
      end
    end
  end
end
