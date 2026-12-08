# encoding: UTF-8
require 'sketchup.rb'
require 'json'

module GD
  module Tools
    # Thicken: yüzey(ler)e kalınlık verip kapalı katıya çevirir (Shapr3D
    # "Thicken"). Seçili yüzler ya da içinde yüzey olan tek bir grup /
    # bileşen kullanılır. Sonuç yeni bir gruptur.
    #  - Yön: yüzün ön yüzü yönünde, ters yönde ya da iki yöne eşit.
    #  - Eğri yüzeylerde köşeler komşu düzlemlerin ötelenmiş kesişimine
    #    taşınır (ShellCore), böylece kalınlık her yerde aynı kalır.
    module Thicken
      SC   = GD::Tools::ShellCore
      PREF = 'GD_Tools_Thicken'.freeze
      SOFT_COS = Math.cos(25.0 * Math::PI / 180.0)

      def self.a(p)
        [p.x.to_f, p.y.to_f, p.z.to_f]
      end

      def self.pt(v)
        Geom::Point3d.new(v[0], v[1], v[2])
      end

      def self.settings
        {
          t: Sketchup.read_default(PREF, 't', 10.mm.to_f).to_f,
          dir: Sketchup.read_default(PREF, 'dir', 'front').to_s,
          keep: Sketchup.read_default(PREF, 'keep', false) ? true : false
        }
      end

      # Bağlı yüzleri tutarlı yöne çevir (orijinale dokunmadan): komşu iki yüz
      # ortak kenarı ters yönde dolaşıyorsa aynı yöne bakar.
      def self.orientation(faces)
        set = {}
        faces.each { |f| set[f] = true }
        flip = {}
        faces.each do |seed|
          next if flip.key?(seed)
          flip[seed] = false
          queue = [seed]
          until queue.empty?
            f = queue.shift
            f.edges.each do |e|
              e.faces.each do |g|
                next if g == f || !set[g] || flip.key?(g)
                same = e.reversed_in?(f) != e.reversed_in?(g)
                flip[g] = same ? flip[f] : !flip[f]
                queue << g
              end
            end
          end
        end
        flip
      end

      def self.loops_of(f)
        [f.outer_loop] + f.loops.reject(&:outer?)
      end

      # Bir yüzün kopyasını (delikleriyle) kurar; düzlemsel değilse üçgenler
      def self.add_copy(ents, f, map, want)
        made = []
        pts = loops_of(f).map { |lp| lp.vertices.map { |v| pt(map[v]) } }
        nf = (ents.add_face(pts[0]) rescue nil)
        if nf
          pts[1..-1].each do |hp|
            hf = (ents.add_face(hp) rescue nil)
            hf.erase! if hf && hf.valid? && hf != nf
          end
          made << nf
        else
          m = f.mesh(0)
          verts = f.vertices
          m.polygons.each do |poly|
            tri = poly.map { |i| m.point_at(i.abs) }
            vs = tri.map { |q| verts.find { |v| v.position == q } }
            next if vs.any?(&:nil?)
            tf = (ents.add_face(vs.map { |v| pt(map[v]) }) rescue nil)
            made << tf if tf
          end
        end
        made.each { |x| x.reverse! if x.valid? && x.normal.dot(want) < 0 }
        made
      end

      # faces: kaynak yüzler (aynı bağlamda), dst: hedef entities.
      # Dönüş: [üst/alt yüz sayısı, kurulamayan parça sayısı]
      def self.build(dst, faces, t, dir)
        t_top, t_bot = case dir
                       when 'back' then [0.0, t]
                       when 'both' then [t / 2.0, t / 2.0]
                       else [t, 0.0]
                       end
        flip = orientation(faces)
        nrm = {}
        faces.each { |f| nrm[f] = flip[f] ? f.normal.reverse : f.normal }
        set = {}
        faces.each { |f| set[f] = true }

        verts = faces.flat_map(&:vertices).uniq
        top = {}
        bot = {}
        verts.each do |v|
          ns = v.faces.select { |f| set[f] }.map { |f| a(nrm[f]) }
          p = a(v.position)
          # offset_vertex normal yönünün tersine öteler
          top[v] = t_top.zero? ? p : SC.offset_vertex(p, ns, -t_top)
          bot[v] = t_bot.zero? ? p : SC.offset_vertex(p, ns, t_bot)
        end

        count = 0
        bad = 0
        soft_keys = {}
        faces.each do |f|
          n = nrm[f]
          tf = add_copy(dst, f, top, n)
          bf = add_copy(dst, f, bot, n.reverse)
          bad += 1 if tf.empty? || bf.empty?
          count += tf.length + bf.length
        end

        # Yumuşak çizgiler üst ve alt yüzeyde de yumuşak kalsın
        faces.flat_map(&:edges).uniq.each do |e|
          next unless e.soft? || e.smooth?
          [top, bot].each do |mp|
            k = [mp[e.start], mp[e.end]].map { |q| q.map { |x| (x * 1000).round } }.sort
            soft_keys[k] = true
          end
        end

        # Kenar şeridi: yalnızca tek seçili yüze bağlı kenarlar
        rims = []
        faces.each do |f|
          f.edges.each do |e|
            next unless e.faces.count { |g| set[g] } == 1
            p1 = e.start.position
            p2 = e.end.position
            d = (p2 - p1).cross(f.normal)
            next if d.length.zero?
            d.normalize!
            mid = Geom.linear_combination(0.5, p1, 0.5, p2)
            probe = f.classify_point(mid.offset(d, 0.1.mm.to_f))
            d.reverse! if [Sketchup::Face::PointInside, Sketchup::Face::PointOnEdge].include?(probe)
            q = [pt(top[e.start]), pt(top[e.end]), pt(bot[e.end]), pt(bot[e.start])]
            made = (dst.add_face(q) rescue nil)
            made = made ? [made] : [[q[0], q[1], q[2]], [q[0], q[2], q[3]]].map { |tr| (dst.add_face(tr) rescue nil) }.compact
            bad += 1 if made.empty?
            made.each { |rf| rf.reverse! if rf.valid? && rf.normal.dot(d) < 0 }
            rims.concat(made)
          end
        end

        # Yumuşatma: kopyalanan yumuşak çizgiler + eğri kenar boyunca şerit
        # yüzleri arasındaki dikişler
        dst.grep(Sketchup::Edge).each do |e|
          k = [e.start.position, e.end.position].map { |q| a(q).map { |x| (x * 1000).round } }.sort
          fs = e.faces
          smooth = soft_keys[k] ||
                   (fs.length == 2 && fs.all? { |x| rims.include?(x) } &&
                    fs[0].normal.dot(fs[1].normal) > SOFT_COS)
          next unless smooth
          e.soft = true
          e.smooth = true
        end
        [count, bad]
      end

      # Seçimden kaynak yüzleri bul. Dönüş: [faces, kaynak grup ya da nil] ya da hata metni
      def self.source(model)
        sel = model.selection.to_a
        faces = sel.grep(Sketchup::Face)
        objs = sel.select { |e| e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance) }
        return [faces, nil] if !faces.empty? && objs.empty?
        if faces.empty? && objs.length == 1
          ef = objs[0].definition.entities.grep(Sketchup::Face)
          return 'Seçilen grubun içinde yüzey yok.' if ef.empty?
          return [ef, objs[0]]
        end
        return 'Hiçbir şey seçili değil.' if sel.empty?
        return "#{objs.length} nesne seçili; Thicken bir seferde tek grup ya da bileşene uygulanır." if objs.length > 1
        return 'Seçimde hem gruplanmamış yüzeyler hem grup var.' unless faces.empty? || objs.empty?
        'Seçimde yüzey yok (yalnızca çizgi seçilmiş).'
      end

      def self.run(opts)
        model = Sketchup.active_model
        src = source(model)
        if src.is_a?(String)
          UI.messagebox("#{src}\n\nThicken için kalınlaştırılacak yüzeyleri ya da içinde yüzey olan tek bir grup / bileşeni seçin.")
          return
        end
        faces, obj = src
        model.start_operation('GD Tools: Thicken', true)
        begin
          parent = model.active_entities
          grp = parent.add_group
          grp.transformation = obj.transformation if obj
          made, bad = build(grp.entities, faces, opts[:t], opts[:dir])
          if made.zero?
            model.abort_operation
            UI.messagebox('Kalınlık verilecek yüzey oluşturulamadı.')
            return
          end
          unless opts[:keep]
            if obj
              grp.layer = obj.layer
              obj.erase!
            else
              edges = faces.flat_map(&:edges).uniq
              parent.erase_entities(faces.select(&:valid?))
              loose = edges.select { |e| e.valid? && e.faces.empty? }
              parent.erase_entities(loose) unless loose.empty?
            end
          end
          model.commit_operation
          model.selection.clear
          model.selection.add(grp) if grp.valid?
          solid = grp.manifold? rescue false
          msg  = "Thicken tamamlandı: kalınlık #{opts[:t].to_l}, "
          msg += { 'front' => 'ön yüz yönünde', 'back' => 'arka yönde', 'both' => 'iki yöne eşit' }[opts[:dir]] || 'ön yüz yönünde'
          msg += ".\n• #{faces.length} yüzey kalınlaştırıldı, sonuç yeni bir grup"
          msg += "\n• Sonuç #{solid ? 'kapalı bir katı' : 'katı değil'}"
          msg += "\n• #{bad} parça kurulamadı: kalınlık bu yüzeyin ince/keskin kısımları için fazla olabilir" if bad > 0
          msg += "\n\nCtrl+Z ile geri alınır."
          UI.messagebox(msg)
        rescue => e
          model.abort_operation
          UI.messagebox("Thicken başarısız oldu, işlem geri alındı:\n#{e.message}")
        end
      end

      def self.dialog_html(s, info)
        h = GD::Tools.method(:h)
        opt = lambda { |v, label| "<option value=\"#{v}\"#{s[:dir] == v ? ' selected' : ''}>#{label}</option>" }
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
  <label class="row"><span>Kalınlık</span><input type="text" id="t" value="#{h.call(s[:t].to_l.to_s)}"></label>
  <label class="row"><span>Yön</span><select id="dir">
    #{opt.call('front', 'Ön yüz yönünde')}
    #{opt.call('back', 'Arka yönde')}
    #{opt.call('both', 'İki yöne eşit')}
  </select></label>
  <label class="row"><span>Orijinal yüzeyi koru</span><input type="checkbox" id="keep"#{s[:keep] ? ' checked' : ''}></label>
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
    sketchup.ok(JSON.stringify({ t: document.getElementById('t').value,
      dir: document.getElementById('dir').value, keep: document.getElementById('keep').checked }));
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
        src = source(Sketchup.active_model)
        if src.is_a?(String)
          UI.messagebox("#{src}\n\nThicken için kalınlaştırılacak yüzeyleri ya da içinde yüzey olan tek bir grup / bileşeni seçin.")
          return
        end
        faces, obj = src
        info = obj ? "Gruptaki #{faces.length} yüzey kalınlaştırılacak." : "#{faces.length} yüzey kalınlaştırılacak."
        info += ' Sonuç yeni bir grup olur.'
        dlg = UI::HtmlDialog.new(dialog_title: 'GD Tools — Thicken', preferences_key: 'GD_Tools_ThickenDialog',
                                 scrollable: false, resizable: false, width: 380, height: 310,
                                 style: UI::HtmlDialog::STYLE_DIALOG)
        dlg.set_html(dialog_html(settings, info))
        dlg.add_action_callback('cancel') { |_c| dlg.close }
        dlg.add_action_callback('ok') do |_c, json|
          d = JSON.parse(json.to_s)
          t = GD::Tools.parse_length(d['t'])
          if t.nil? || t <= 0
            dlg.execute_script("showError('Kalınlık okunamadı. Örnek: 5 mm veya 2 cm')")
          else
            opts = { t: t, dir: %w[front back both].include?(d['dir']) ? d['dir'] : 'front', keep: d['keep'] ? true : false }
            Sketchup.write_default(PREF, 't', t)
            Sketchup.write_default(PREF, 'dir', opts[:dir])
            Sketchup.write_default(PREF, 'keep', opts[:keep])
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
