# encoding: UTF-8
require 'sketchup.rb'

module GD
  module Tools
    # 3D baskı: 3MF dışa aktarma ve baskıya hazırlık kontrolü.
    #  - Her grup / bileşen ayrı nesne olur (Bambu Studio vb. ayrı parça görür),
    #    birim milimetre.
    #  - Kontrol: açık kenar (delik), 2'den fazla yüze bağlı kenar, ters yüz,
    #    parça sayısı, hacim, ölçüler ve tabla sığması. Ters yüzler ve boşta
    #    kalan çizgiler tek tıkla düzeltilebilir.
    module Print3D
      MC = GD::Tools::MeshCore
      MM = 25.4 # SketchUp iç birimi inç
      BED = 256.0 # Bambu Lab A1 / P1S tabla ölçüsü (mm)

      def self.visible?(e)
        return false if e.respond_to?(:hidden?) && e.hidden?
        return false if e.respond_to?(:layer) && e.layer && !e.layer.visible?
        true
      end

      # Bir entities koleksiyonundaki (iç içe gruplar dahil) tüm üçgenler, mm
      def self.triangles(ents, tr, out = [])
        ents.each do |e|
          next unless visible?(e)
          case e
          when Sketchup::Face
            m = e.mesh(0)
            want = e.normal.transform(tr)
            m.polygons.each do |poly|
              pts = poly.map { |i| m.point_at(i.abs).transform(tr) }
              v = (pts[1] - pts[0]).cross(pts[2] - pts[0])
              pts.reverse! if v.valid? && want.valid? && v.dot(want) < 0
              out << pts.map { |p| [p.x.to_f * MM, p.y.to_f * MM, p.z.to_f * MM] }
            end
          when Sketchup::Group, Sketchup::ComponentInstance
            triangles(e.definition.entities, tr * e.transformation, out)
          end
        end
        out
      end

      def self.name_of(e)
        n = e.name.to_s
        n = e.definition.name.to_s if n.empty? && e.is_a?(Sketchup::ComponentInstance)
        n.empty? ? (e.is_a?(Sketchup::Group) ? 'Grup' : 'Bileşen') : n
      end

      # [[ad, üçgenler, nesne ya da nil], ...]
      def self.objects(model)
        sel = model.selection.to_a
        src = sel.empty? ? model.active_entities.to_a : sel
        id = Geom::Transformation.new
        out = []
        src.select { |e| (e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)) && visible?(e) }.each_with_index do |e, i|
          tris = triangles([e], id)
          out << ["#{name_of(e)} #{i + 1}", tris, e] unless tris.empty?
        end
        loose = src.grep(Sketchup::Face)
        unless loose.empty?
          tris = triangles(loose, id)
          out << [sel.empty? ? 'Çizim' : 'Seçim', tris, nil] unless tris.empty?
        end
        out
      end

      def self.fmt(x)
        format('%.1f', x).sub('.', ',')
      end

      def self.report(objs)
        lines = []
        fixable = []
        issues = 0
        objs.each do |name, tris, obj|
          r = MC.analyze(tris)
          s = r[:size]
          probs = []
          probs << "#{r[:free]} açık kenar (delik / eksik yüz)" if r[:free] > 0
          probs << "#{r[:multi]} kenar 2'den fazla yüze bağlı (iç yüz ya da birbirine değen parçalar)" if r[:multi] > 0
          probs << "#{r[:flipped]} kenarda ters yüz" if r[:flipped] > 0
          probs << 'yüzler içe dönük (hacim negatif)' if r[:free].zero? && r[:flipped].zero? && r[:volume] < 0
          probs << "tablaya sığmıyor (#{BED.to_i} mm)" if s.max > BED
          fixable << obj if obj && (r[:flipped] > 0 || r[:volume] < 0)
          issues += 1 unless probs.empty?
          head = "#{probs.empty? ? '✓' : '✗'} #{name}: #{s.map { |x| fmt(x) }.join(' × ')} mm"
          head += ", #{fmt(r[:volume].abs / 1000.0)} cm³" if r[:free].zero?
          head += ", #{r[:shells]} parça" if r[:shells] > 1
          lines << head
          probs.each { |p| lines << "    – #{p}" }
        end
        [lines, issues, fixable]
      end

      # Ters yüzleri düzelt (ışın sayımıyla dışa çevir) ve boşta çizgileri sil
      def self.fix(objs)
        model = Sketchup.active_model
        model.start_operation('GD Tools: Baskı için düzelt', true)
        n = 0
        objs.each do |o|
          next unless o.valid?
          o.make_unique if o.respond_to?(:make_unique) && o.definition.count_instances > 1 && o.is_a?(Sketchup::Group)
          ents = o.definition.entities
          n += GD::Tools::Shell.orient_outward(ents)
          stray = ents.grep(Sketchup::Edge).select { |e| e.faces.empty? }
          ents.erase_entities(stray) unless stray.empty?
        end
        model.commit_operation
        n
      end

      def self.check
        model = Sketchup.active_model
        objs = objects(model)
        return UI.messagebox('Kontrol edilecek yüzey bulunamadı. Grupları / bileşenleri seçin ya da seçimi boş bırakıp tüm modeli kontrol edin.') if objs.empty?
        lines, issues, fixable = report(objs)
        msg = "Baskıya hazırlık kontrolü (#{objs.length} nesne):\n\n#{lines.join("\n")}\n\n"
        msg += issues.zero? ? 'Hepsi baskıya hazır görünüyor.' : "#{issues} nesnede sorun var."
        if fixable.empty?
          msg += "\n\nAçık kenarlar için: grubun içine girip GD Tools → Yüzey Oluştur → Açık uçları seç ile delikleri bulabilirsiniz." if issues > 0
          return UI.messagebox(msg)
        end
        msg += "\n\nTers yüzler #{fixable.length} nesnede otomatik düzeltilebilir. Düzeltilsin mi?"
        return unless UI.messagebox(msg, MB_YESNO) == IDYES
        n = fix(fixable)
        lines2, issues2, = report(objects(model))
        UI.messagebox("#{n} yüz çevrildi.\n\n#{lines2.join("\n")}\n\n#{issues2.zero? ? 'Hepsi baskıya hazır.' : "#{issues2} nesnede hâlâ sorun var."}")
      end

      def self.export
        model = Sketchup.active_model
        objs = objects(model)
        return UI.messagebox('Dışa aktarılacak yüzey bulunamadı.') if objs.empty?
        base = model.title.to_s.empty? ? 'model' : model.title
        dir = model.path.to_s.empty? ? nil : File.dirname(model.path)
        path = UI.savepanel('3MF olarak dışa aktar', dir, "#{base}.3mf")
        return unless path
        path += '.3mf' unless path.downcase.end_with?('.3mf')
        # Kapalı ama içe dönük nesnelerin üçgenlerini dosyada dışa çevir
        out = objs.map do |name, tris, _|
          r = MC.analyze(tris)
          tris = tris.map(&:reverse) if r[:watertight] && r[:volume] < 0
          [name, tris]
        end
        n = MC.write_3mf(path, out)
        lines, issues, = report(objs)
        msg = "#{n} nesne 3MF olarak kaydedildi (milimetre):\n#{path}\n\n#{lines.join("\n")}"
        msg += "\n\nUyarı: #{issues} nesnede sorun var; dilimleyici onarmaya çalışır ama sonuç bozuk olabilir. Baskıya hazırlık kontrolüyle düzeltebilirsiniz." if issues > 0
        UI.messagebox(msg)
      rescue => e
        UI.messagebox("3MF dışa aktarılamadı:\n#{e.message}")
      end
    end
  end
end
