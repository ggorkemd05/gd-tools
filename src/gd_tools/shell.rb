# encoding: UTF-8
require 'sketchup.rb'
require 'json'

module GD
  module Tools
    # Shell: katıyı verilen et kalınlığında içi boş kabuğa çevirir.
    #  - Grup seçiliyse: kapalı kabuk (içinde boşluk).
    #  - Grubun içine girip yüzey(ler) seçiliyse: o yüzeyler açık kalır,
    #    açıklığın kenarı dış ve iç kabuğu birleştiren dudak yüzeyiyle kapanır.
    #  - Yön: içeri (varsayılan) ya da dışarı.
    module Shell
      SC   = GD::Tools::ShellCore
      PREF = 'GD_Tools_Shell'.freeze

      def self.a(p)
        [p.x.to_f, p.y.to_f, p.z.to_f]
      end

      def self.pt(v)
        Geom::Point3d.new(v[0], v[1], v[2])
      end

      def self.settings
        {
          t: Sketchup.read_default(PREF, 't', 3.mm.to_f).to_f,
          out: Sketchup.read_default(PREF, 'out', false)
        }
      end

      # Yüzlerin dışa bakmasını sağla (katı olmasa da ışın sayımıyla)
      def self.orient_outward(ents)
        faces = ents.grep(Sketchup::Face)
        tris = faces.flat_map do |f|
          m = f.mesh(0)
          m.polygons.map { |poly| poly.map { |i| a(m.point_at(i.abs)) } }
        end
        mesh = GD::Tools::BoolCore::Mesh.new(tris)
        off = 0.05.mm.to_f
        n = 0
        faces.each do |f|
          c = GD::Tools::Bool.interior_point(f, Geom::Transformation.new)
          next unless c
          if mesh.inside?(a(c.offset(f.normal, off)))
            f.reverse!
            n += 1
          end
        end
        n
      end

      # --------------------------------------------------------------
      # Kabuk
      # --------------------------------------------------------------
      def self.build(ents, open_faces, t, outward)
        # Hiçbir yüze bağlı olmayan çizgiler (ör. iki eksik yüzün ortak
        # kenarı) kabuğa engel olur: önce temizle
        stray = ents.grep(Sketchup::Edge).select { |e| e.faces.empty? }
        ents.erase_entities(stray) unless stray.empty?
        faces = ents.grep(Sketchup::Face)
        open = {}
        open_faces.each { |f| open[f] = true }
        keep = faces.reject { |f| open[f] }

        # Köşe -> bağlı yüzlerin normalleri (açılan yüzler de düzlemi tanımlar)
        verts = faces.flat_map(&:vertices).uniq
        sign = outward ? -1.0 : 1.0
        map = {}
        verts.each do |v|
          # Açılan yüzler hesaba katılmaz: duvarlar ağza kadar dik çıkar
          ns = v.faces.select { |f| faces.include?(f) && !open[f] }.map { |f| a(f.normal) }
          map[v] = SC.offset_vertex(a(v.position), ns, t * sign)
        end

        # Silinmeden önce açıklığın sınır kenarlarını topla
        rims = []
        open_faces.each do |f|
          f.edges.each do |e|
            next unless e.faces.any? { |g| !open[g] && faces.include?(g) }
            # Dudak yüzü, açılan yüzün dışa baktığı yöne bakmalı
            rims << [e.start, e.end, f.normal]
          end
        end

        # Modelde zaten eksik olan yüzlerin açıklığı: yalnızca tek yüze bağlı
        # kenarlar. Dudak yüzü, yüzün içinden dışarı (kenara dik, yüz
        # düzleminde) bakar.
        keep.each do |f|
          f.edges.each do |e|
            next unless e.faces.count { |g| faces.include?(g) } == 1
            p1 = e.start.position
            p2 = e.end.position
            dir = p2 - p1
            next if dir.length.zero?
            d = dir.cross(f.normal)
            next if d.length.zero?
            d.normalize!
            mid = Geom.linear_combination(0.5, p1, 0.5, p2)
            probe = 0.01.mm.to_f * 10
            inside = f.classify_point(mid.offset(d, probe))
            d.reverse! if [Sketchup::Face::PointInside, Sketchup::Face::PointOnEdge].include?(inside)
            rims << [e.start, e.end, d]
          end
        end

        new_faces = []
        bad = 0
        keep.each do |f|
          loops = [f.outer_loop] + f.loops.reject(&:outer?)
          pts = loops.map { |lp| lp.vertices.map { |v| pt(map[v]) } }
          nf = (ents.add_face(pts[0]) rescue nil)
          if nf
            pts[1..-1].each do |hp|
              hf = (ents.add_face(hp) rescue nil)
              hf.erase! if hf && hf.valid? && hf != nf
            end
            new_faces << [nf, f.normal]
          else
            # Düzlemsel değilse üçgenlere bölerek kur
            m = f.mesh(0)
            m.polygons.each do |poly|
              tri = poly.map { |i| m.point_at(i.abs) }
              vs = tri.map { |q| verts.find { |v| v.position == q } }
              next bad += 1 if vs.any?(&:nil?)
              tf = (ents.add_face(vs.map { |v| pt(map[v]) }) rescue nil)
              tf ? new_faces << [tf, f.normal] : bad += 1
            end
          end
        end

        # Dudak yüzleri (açıklığın kenarında dış ile iç kabuğu birleştirir)
        rims.each do |v1, v2, nrm|
          q = [v1.position, v2.position, pt(map[v2]), pt(map[v1])]
          made = (ents.add_face(q) rescue nil)
          made = [made] if made
          # Düzlemsel değilse iki üçgen
          made ||= [[q[0], q[1], q[2]], [q[0], q[2], q[3]]].map { |tr| (ents.add_face(tr) rescue nil) }.compact
          bad += 1 if made.empty?
          made.each { |rf| rf.reverse! if rf.valid? && rf.normal.dot(nrm) < 0 }
        end

        # Açılan yüzleri kaldır (kenarları dudak yüzlerinde kalır); iki açık
        # yüzün ortak kenarı gibi boşta kalan çizgileri de sil
        open_edges = open_faces.flat_map(&:edges).uniq
        ents.erase_entities(open_faces.select(&:valid?)) unless open_faces.empty?
        loose = open_edges.select { |e| e.valid? && e.faces.empty? }
        ents.erase_entities(loose) unless loose.empty?

        # Yönler: içeri kabukta yeni yüzler boşluğa bakar (orijinalin tersi);
        # dışarı kabukta yeni yüzler dışa, orijinaller boşluğa bakar.
        if outward
          new_faces.each { |nf, n0| nf.reverse! if nf.valid? && nf.normal.dot(n0) < 0 }
          keep.each { |f| f.reverse! if f.valid? }
        else
          new_faces.each { |nf, n0| nf.reverse! if nf.valid? && nf.normal.dot(n0) > 0 }
        end
        [new_faces.length, bad]
      end

      # Orijinal yumuşak çizgilerin karşılığını iç kabukta da yumuşat
      def self.copy_soft(ents, soft_pairs)
        idx = {}
        ents.grep(Sketchup::Edge).each do |e|
          k = [e.start.position, e.end.position].map { |p| a(p).map { |x| (x * 1000).round } }.sort
          idx[k] = e
        end
        soft_pairs.each do |p1, p2|
          k = [p1, p2].map { |p| p.map { |x| (x * 1000).round } }.sort
          e = idx[k]
          next unless e
          e.soft = true
          e.smooth = true
        end
      end

      def self.run(opts)
        model = Sketchup.active_model
        sel = model.selection.to_a
        path = model.active_path
        inside = path && !path.empty?
        if inside
          target = path.last
          open_faces = sel.grep(Sketchup::Face)
          ents = model.active_entities
        else
          groups = sel.select { |e| e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance) }
          if groups.length != 1
            UI.messagebox("Bir grup ya da bileşen seçin.\n\n" \
                          'Bazı yüzeylerin açık kalmasını istiyorsanız grubun içine çift tıklayıp o yüzeyleri seçin.')
            return
          end
          target = groups.first
          open_faces = []
          ents = nil
        end

        model.start_operation('GD Tools: Shell', true)
        begin
          unless inside
            # Kopyalanmış gruplar / bileşenler aynı tanımı paylaşır: yalnız bu nesne değişsin
            target.make_unique if target.definition.count_instances > 1
            ents = target.definition.entities
          end
          if ents.grep(Sketchup::Face).empty?
            model.abort_operation
            UI.messagebox('Seçilen nesnede yüzey yok.')
            return
          end
          flipped = orient_outward(ents)
          soft = ents.grep(Sketchup::Edge).select(&:soft?)
          # Yumuşak çizgilerin iç kabuktaki karşılıkları (köşe eşlemesi sonrası)
          made, bad = nil
          verts_before = ents.grep(Sketchup::Face).flat_map(&:vertices).uniq
          sign = opts[:out] ? -1.0 : 1.0
          vmap = {}
          verts_before.each do |v|
            ns = v.faces.reject { |f| open_faces.include?(f) }.map { |f| a(f.normal) }
            vmap[v] = SC.offset_vertex(a(v.position), ns, opts[:t] * sign)
          end
          soft_pairs = soft.map { |e| [vmap[e.start], vmap[e.end]] }.reject { |p1, p2| p1.nil? || p2.nil? }
          made, bad = build(ents, open_faces, opts[:t], opts[:out])
          copy_soft(ents, soft_pairs)
          model.commit_operation
        rescue => e
          model.abort_operation
          UI.messagebox("Shell başarısız oldu, işlem geri alındı:\n#{e.message}")
          return
        end

        solid = (target.respond_to?(:manifold?) && target.manifold?) rescue false
        msg  = "Shell tamamlandı: et kalınlığı #{opts[:t].to_l}, #{opts[:out] ? 'dışarı' : 'içeri'}.\n"
        msg += "• #{open_faces.length} yüzey açık bırakıldı\n" unless open_faces.empty?
        msg += "• #{flipped} ters dönmüş yüz düzeltildi\n" if flipped > 0
        msg += "• Sonuç #{solid ? 'kapalı bir katı' : 'katı değil'}\n" unless inside
        if bad > 0
          msg += "• #{bad} parça oluşturulamadı: kalınlık bu nesnenin ince kısımları için fazla olabilir\n"
        end
        msg += "\nCtrl+Z ile geri alınır."
        UI.messagebox(msg)
      end

      # --------------------------------------------------------------
      # Pencere
      # --------------------------------------------------------------
      def self.dialog_html(s, info)
        h = GD::Tools.method(:h)
        <<-HTML
<!DOCTYPE html>
<html><head><meta charset="utf-8">
<style>
  * { box-sizing: border-box; }
  body { margin: 0; padding: 16px 20px 12px; font: 13px -apple-system, "Segoe UI", sans-serif;
         background: #ececec; color: #222; display: flex; flex-direction: column; min-height: 100vh; }
  .info { font-size: 12px; color: #555; margin-bottom: 10px; line-height: 1.4; }
  .row { display: flex; align-items: center; justify-content: space-between; padding: 7px 0; }
  input[type=text] { width: 120px; padding: 4px 6px; font-size: 13px; border: 1px solid #aaa; border-radius: 4px; }
  select { font-size: 13px; padding: 3px 4px; border: 1px solid #aaa; border-radius: 4px; background: #fff; }
  .err { color: #c0392b; font-size: 12px; min-height: 14px; }
  .btns { display: flex; justify-content: flex-end; gap: 10px; margin-top: 14px; }
  button { padding: 6px 18px; font-size: 13px; border-radius: 6px; border: 1px solid #aaa; background: #fff; cursor: pointer; }
  button.ok { background: #2f7cf6; color: #fff; border-color: #2f7cf6; }
  .footer { margin-top: auto; padding-top: 12px; text-align: center; font-size: 11px; color: #888; }
</style></head>
<body>
  <div class="info">#{h.call(info)}</div>
  <label class="row"><span>Et kalınlığı</span><input type="text" id="t" value="#{h.call(s[:t].to_l.to_s)}"></label>
  <label class="row"><span>Yön</span><select id="out">
    <option value="0"#{s[:out] ? '' : ' selected'}>İçeri (dış ölçü korunur)</option>
    <option value="1"#{s[:out] ? ' selected' : ''}>Dışarı (iç ölçü korunur)</option>
  </select></label>
  <div class="err" id="err"></div>
  <div class="btns">
    <button onclick="sketchup.cancel()">Vazgeç</button>
    <button class="ok" onclick="ok()">Uygula</button>
  </div>
  <div class="footer">Created by GD</div>
<script>
  var sent = false;
  function ok() {
    if (sent) return;
    sent = true;
    sketchup.ok(JSON.stringify({ t: document.getElementById('t').value, out: document.getElementById('out').value === '1' }));
  }
  function showError(m) { sent = false; document.getElementById('err').textContent = m; }
  document.addEventListener('keydown', function (e) {
    if (e.key === 'Enter') ok();
    if (e.key === 'Escape') sketchup.cancel();
  });
</script>
</body></html>
        HTML
      end

      def self.start
        model = Sketchup.active_model
        path = model.active_path
        if path && !path.empty?
          n = model.selection.grep(Sketchup::Face).length
          info = n.zero? ? 'Grubun içindesiniz: yüzey seçilmedi, kapalı kabuk yapılacak.' : "#{n} yüzey açık bırakılacak."
          return show_dialog(info)
        end

        sel    = model.selection.to_a
        objs   = sel.select { |e| e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance) }
        loose  = sel.select { |e| e.is_a?(Sketchup::Face) || e.is_a?(Sketchup::Edge) }

        if objs.empty? && !loose.empty?
          # Gruplanmamış geometri: uyar, isterse gruplayıp devam et
          r = UI.messagebox("Shell yalnızca grup ya da bileşen üzerinde çalışır.\n" \
                            "Seçimin gruplanmamış çizgi / yüzeylerden oluşuyor.\n\n" \
                            "Seçimi (bağlı tüm geometriyle birlikte) gruplayıp devam edilsin mi?\n\n" \
                            'Evet: gruplar ve devam eder    Hayır: vazgeçer', MB_YESNO)
          return unless r == IDYES
          geo = loose.flat_map(&:all_connected).uniq
          model.start_operation('GD Tools: Grupla', true)
          g = model.active_entities.add_group(geo)
          model.commit_operation
          model.selection.clear
          model.selection.add(g)
          return show_dialog('Seçim gruplandı. Kapalı kabuk yapılacak (açık bırakılacak yüzey seçmek için grubun içine girin).')
        end

        if objs.length != 1 || !loose.empty?
          why = if objs.empty?
                  'Hiçbir şey seçili değil.'
                elsif objs.length > 1
                  "#{objs.length} nesne seçili; Shell bir seferde tek nesneye uygulanır."
                else
                  'Seçimde grubun yanında gruplanmamış çizgi / yüzeyler de var.'
                end
          UI.messagebox("#{why}\n\nShell için tek bir grup ya da bileşen seçin.\n" \
                        'Bazı yüzeylerin açık kalmasını istiyorsanız grubun içine çift tıklayıp o yüzeyleri seçin.')
          return
        end
        show_dialog('Kapalı kabuk yapılacak (açık bırakılacak yüzey seçmek için grubun içine girin).')
      end

      def self.show_dialog(info)
        dlg = UI::HtmlDialog.new(dialog_title: 'GD Tools — Shell', preferences_key: 'GD_Tools_ShellDialog',
                                 scrollable: false, resizable: false, width: 380, height: 280,
                                 style: UI::HtmlDialog::STYLE_DIALOG)
        dlg.set_html(dialog_html(settings, info))
        dlg.add_action_callback('cancel') { |_c| dlg.close }
        dlg.add_action_callback('ok') do |_c, json|
          d = JSON.parse(json.to_s)
          t = GD::Tools.parse_length(d['t'])
          if t.nil? || t <= 0
            dlg.execute_script("showError('Kalınlık okunamadı. Örnek: 3 mm veya 20 cm')")
          else
            opts = { t: t, out: d['out'] ? true : false }
            Sketchup.write_default(PREF, 't', t)
            Sketchup.write_default(PREF, 'out', opts[:out])
            dlg.close
            GD::Tools.later { run(opts) }
          end
        end
        dlg.center
        dlg.show
        dlg
      end
    end
  end
end
