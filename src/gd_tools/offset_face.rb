# encoding: UTF-8
require 'sketchup.rb'

module GD
  module Tools
    # Offset face: seçili yüzleri kendi normalleri yönünde öteler; komşu
    # yüzler kendi düzlemlerinde kalır, yalnızca uzar ya da kısalır (Shapr3D
    # "Offset face"). Push/Pull'dan farkı: eğik komşu yüzlerde yeni dik duvar
    # eklemez, eğim korunur; birden fazla yüz birlikte ötelenebilir.
    module OffsetFace
      SC = GD::Tools::ShellCore
      PREF = 'GD_Tools_OffsetFace'.freeze

      def self.a(p)
        [p.x.to_f, p.y.to_f, p.z.to_f]
      end

      # Dönüş: [taşınacak köşeler, vektörler] ya da hata metni
      def self.plan(faces, d)
        set = {}
        faces.each { |f| set[f] = true }
        verts = faces.flat_map(&:vertices).uniq
        moves = []
        bad = 0
        verts.each do |v|
          planes = v.faces.map { |f| [a(f.normal), set[f] ? d : 0.0] }
          q = SC.offset_planes(a(v.position), planes)
          if q.nil?
            bad += 1
            next
          end
          moves << [v, Geom::Vector3d.new(q[0] - v.position.x, q[1] - v.position.y, q[2] - v.position.z)]
        end
        if bad > 0
          return "Seçili yüzlerden biri, aynı düzlemdeki seçilmemiş bir yüze bitişik (#{bad} köşe). " \
                 "Bu durumda yüz ötelenirse araya yeni duvar gerekir; bunun için Push/Pull kullanın ya da o komşu yüzü de seçin."
        end
        moves
      end

      def self.run(d)
        model = Sketchup.active_model
        faces = model.selection.grep(Sketchup::Face)
        return alert('Yüz seçilmedi.') if faces.empty?
        mv = plan(faces, d)
        return UI.messagebox(mv) if mv.is_a?(String)
        model.start_operation('GD Tools: Offset face', true)
        begin
          vs = mv.map(&:first)
          vecs = mv.map(&:last)
          model.active_entities.transform_by_vectors(vs, vecs) unless vs.empty?
          model.commit_operation
          far = vecs.map(&:length).max.to_f
          warn = far > d.abs * 3 + 0.001 ? "\nUyarı: bazı köşeler #{far.to_l} kadar taşındı; komşu yüzler çok eğikse şekil beklenmedik olabilir." : ''
          Sketchup.status_text = "Offset face: #{faces.length} yüz #{d.to_l} ötelendi. Ctrl+Z ile geri alınır."
          UI.messagebox("Offset face tamamlandı: #{faces.length} yüz #{d.to_l} ötelendi.#{warn}") unless warn.empty?
        rescue => e
          model.abort_operation
          UI.messagebox("Offset face başarısız oldu, işlem geri alındı:\n#{e.message}")
        end
      end

      def self.alert(why)
        UI.messagebox("#{why}\n\nOffset face için ötelenecek yüz(ler)i seçin (bir grubun içindeyse önce gruba çift tıklayın).\n" \
                      'Pozitif mesafe yüzün ön yüzü yönünde (dışarı), negatif içeri doğru öteler.')
        nil
      end

      def self.start
        faces = Sketchup.active_model.selection.grep(Sketchup::Face)
        return alert('Yüz seçilmedi.') if faces.empty?
        last = Sketchup.read_default(PREF, 'd', 10.mm.to_f).to_f
        r = UI.inputbox(["Mesafe (#{faces.length} yüz; eksi = içeri)"], [last.to_l], 'GD Tools — Offset face')
        return unless r
        d = r[0].to_f
        return UI.messagebox('Mesafe sıfır olamaz.') if d.zero?
        Sketchup.write_default(PREF, 'd', d)
        GD::Tools.later { run(d) }
      end
    end
  end
end
