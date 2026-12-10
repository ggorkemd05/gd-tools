# encoding: UTF-8
require 'sketchup.rb'
require 'json'

module GD
  module Tools
    # Revolve: profil yüzey(ler)ini bir eksen etrafında döndürüp katı üretir
    # (Shapr3D "Revolve"). Profil yüzeyi + eksen olarak bir çizgi ya da
    # kılavuz çizgi seçilir. Tam tur ya da kısmi açı; kısmi açıda iki uç
    # kapatılır. Sonuç yeni bir gruptur.
    module Revolve
      PREF = 'GD_Tools_Revolve'.freeze
      TOL = 0.001
      SOFT_COS = Math.cos(25.0 * Math::PI / 180.0)

      def self.settings
        {
          angle: Sketchup.read_default(PREF, 'angle', 360.0).to_f,
          seg: Sketchup.read_default(PREF, 'seg', 24).to_i,
          keep: Sketchup.read_default(PREF, 'keep', false) ? true : false
        }
      end

      def self.key(p)
        [p.x, p.y, p.z].map { |v| (v.to_f * 1000).round }
      end

      # Seçimi çözümle: [yüzler, eksen noktası, eksen yönü, eksen nesnesi] ya da hata metni
      def self.parse(sel)
        faces = sel.grep(Sketchup::Face)
        cls = sel.grep(Sketchup::ConstructionLine)
        fedges = faces.flat_map(&:edges)
        axes = sel.grep(Sketchup::Edge)
        # Yüz seçilince kenarları da seçilmiş olabilir: yüzlere ait olmayan
        # çizgiler öncelikli; yoksa yüz kenarlarından biri tek başına seçilmiş olmalı
        free_axes = axes.reject { |e| fedges.include?(e) }
        if faces.empty?
          return 'Hiçbir şey seçili değil.' if sel.empty?
          return 'Profil yüzeyi seçilmedi.'
        end
        cand = if !cls.empty? then cls
               elsif !free_axes.empty? then free_axes
               else
                 # Yalnızca profil kenarlarından biri ekstra seçilmişse (yüz + kenarlarının
                 # tümü değil) onu eksen say
                 only = axes.select { |e| fedges.include?(e) }
                 only.length == 1 ? only : []
               end
        if cand.empty?
          return 'Eksen seçilmedi.' if axes.empty?
          return 'Eksen belirlenemedi: yüzün bütün kenarları seçili. Yüzü ve eksen olacak tek çizgiyi seçin.'
        end
        # Birden fazla bağlı çizgi (eğri, kırık çizgi) ya da profile dik tek
        # çizgi seçilmişse döndürme değil, yol boyunca süpürme (Sweep) yapılır
        sweepy = cand.length > 1 ||
                 (cand[0].is_a?(Sketchup::Edge) && cand[0].line[1].dot(faces[0].normal).abs > 0.1)
        if sweepy
          return [:sweep, GD::Tools::Sweep.parse_with(faces, cand)] if cand.all? { |c| c.is_a?(Sketchup::Edge) }
          return 'Birden fazla kılavuz çizgi seçili; eksen olarak tek bir çizgi ya da kılavuz çizgi seçin.'
        end
        ax = cand[0]
        if ax.is_a?(Sketchup::ConstructionLine)
          a0 = ax.position
          dir = ax.direction
        else
          a0 = ax.start.position
          dir = ax.end.position - ax.start.position
        end
        return 'Eksen çizgisinin uzunluğu sıfır.' unless dir.valid? && dir.length > 0
        dir = dir.normalize

        # Profil, eksenle aynı düzlemdeyse eksenin iki yanına geçmemeli
        pl = faces[0].plane
        n = faces[0].normal
        coplanar = a0.distance_to_plane(pl).to_f < TOL && n.dot(dir).abs < 1e-6
        if coplanar
          sides = faces.flat_map(&:vertices).uniq.map do |v|
            s = dir.cross(v.position - a0).dot(n)
            s.abs < TOL ? 0 : (s > 0 ? 1 : -1)
          end.uniq - [0]
          return 'Profil eksenin iki yanına geçiyor; döndürülen yüzey kendini keser. Profili eksenin tek yanında çizin.' if sides.length > 1
        end
        [faces, a0, dir, ax]
      end

      def self.add_face_safe(ents, pts, made)
        f = (ents.add_face(pts) rescue nil)
        if f
          made << f
        elsif pts.length == 4
          [[pts[0], pts[1], pts[2]], [pts[0], pts[2], pts[3]]].each do |tr|
            g = (ents.add_face(tr) rescue nil)
            made << g if g
          end
        end
      end

      def self.build(dst, faces, a0, dir, angle, seg)
        full = (angle - 360.0).abs < 1e-6
        n = full ? [seg, 3].max : [(seg * angle / 360.0).ceil, 1].max
        steps = full ? n : n + 1
        rad = angle * Math::PI / 180.0
        trs = (0...steps).map { |i| Geom::Transformation.rotation(a0, dir, rad * i / n) }
        verts = faces.flat_map(&:vertices).uniq
        on_axis = {}
        rings = {}
        verts.each do |v|
          p = v.position
          on_axis[v] = p.distance_to_line([a0, dir]).to_f < TOL
          rings[v] = on_axis[v] ? [p.project_to_line([a0, dir])] * steps : trs.map { |t| p.transform(t) }
        end
        at = lambda { |v, i| rings[v][full ? i % n : i] }

        set = {}
        faces.each { |f| set[f] = true }
        sweep = faces.flat_map(&:edges).uniq.select { |e| e.faces.count { |g| set[g] } == 1 }

        made = []
        meridian = {}
        sweep.each do |e|
          v1 = e.start
          v2 = e.end
          next if on_axis[v1] && on_axis[v2]
          n.times do |i|
            q = [at.call(v1, i), at.call(v2, i), at.call(v2, i + 1), at.call(v1, i + 1)]
            uniq = q.uniq { |p| key(p) }
            add_face_safe(dst, uniq.length == 4 ? q : uniq, made) if uniq.length >= 3
            if i > 0 || full
              meridian[[key(at.call(v1, i)), key(at.call(v2, i))].sort] = true
            end
          end
        end

        caps = []
        unless full
          [0, n].each do |i|
            faces.each do |f|
              loops = [f.outer_loop] + f.loops.reject(&:outer?)
              pts = loops.map { |lp| lp.vertices.map { |v| at.call(v, i) } }
              cf = (dst.add_face(pts[0]) rescue nil)
              next unless cf
              pts[1..-1].each do |hp|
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
          k = [key(e.start.position), key(e.end.position)].sort
          next unless meridian[k] || fs[0].normal.dot(fs[1].normal) > SOFT_COS
          e.soft = true
          e.smooth = true
        end
        made.length + caps.length
      end

      def self.run(opts)
        model = Sketchup.active_model
        r = parse(model.selection.to_a)
        return alert(r) if r.is_a?(String)
        return GD::Tools::Sweep.run({ keep: opts[:keep] }, r[1]) if r[0] == :sweep && !r[1].is_a?(String)
        faces, a0, dir, ax = r
        model.start_operation('GD Tools: Revolve', true)
        begin
          ents = model.active_entities
          grp = ents.add_group
          count = build(grp.entities, faces, a0, dir, opts[:angle], opts[:seg])
          if count.zero?
            model.abort_operation
            return UI.messagebox('Döndürülecek yüzey oluşturulamadı (profil eksenin üzerinde olabilir).')
          end
          unless opts[:keep]
            edges = faces.flat_map(&:edges).uniq
            ents.erase_entities(faces.select(&:valid?))
            loose = edges.select { |e| e.valid? && e.faces.empty? && e != ax }
            ents.erase_entities(loose) unless loose.empty?
          end
          model.commit_operation
          model.selection.clear
          model.selection.add(grp)
          solid = grp.manifold? rescue false
          msg  = "Revolve tamamlandı: #{opts[:angle].round(2)}°, #{opts[:seg]} segment (tam tur için).\n"
          msg += "• Sonuç yeni bir grup, #{solid ? 'kapalı bir katı' : 'katı değil (profil açık ya da kendini kesiyor olabilir)'}\n"
          msg += "\nCtrl+Z ile geri alınır."
          UI.messagebox(msg)
        rescue => e
          model.abort_operation
          UI.messagebox("Revolve başarısız oldu, işlem geri alındı:\n#{e.message}")
        end
      end

      def self.alert(why)
        UI.messagebox("#{why}\n\nRevolve için:\n" \
                      "• Döndürülecek profil yüzeyini seçin\n" \
                      "• Shift ile eksen olacak çizgiyi (ya da kılavuz çizgiyi) de seçin\n\n" \
                      'Eksen profilin bir kenarı da olabilir; o zaman yüzü ve yalnızca o kenarı seçin.')
        nil
      end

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
  .err { color: #c0392b; font-size: 12px; min-height: 14px; }
  .btns { display: flex; justify-content: flex-end; gap: 10px; margin-top: 14px; }
  button { padding: 6px 18px; font-size: 13px; border-radius: 6px; border: 1px solid #aaa; background: #fff; cursor: pointer; }
  button.ok { background: #2f7cf6; color: #fff; border-color: #2f7cf6; }
  .footer { margin-top: auto; padding-top: 12px; text-align: center; font-size: 11px; color: #888; }
</style></head>
<body>
  <div class="info">#{h.call(info)}</div>
  <label class="row"><span>Açı (derece)</span><input type="text" id="angle" value="#{s[:angle].round(3)}"></label>
  <label class="row"><span>Segment (tam tur için)</span><input type="text" id="seg" value="#{s[:seg]}"></label>
  <label class="row"><span>Profili koru</span><input type="checkbox" id="keep"#{s[:keep] ? ' checked' : ''}></label>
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
    sketchup.ok(JSON.stringify({ angle: document.getElementById('angle').value,
      seg: document.getElementById('seg').value, keep: document.getElementById('keep').checked }));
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
        r = parse(Sketchup.active_model.selection.to_a)
        return alert(r) if r.is_a?(String)
        if r[0] == :sweep
          return GD::Tools::Sweep.alert(r[1]) if r[1].is_a?(String)
          return GD::Tools::Sweep.start(r[1])
        end
        faces, _a0, _dir, ax = r
        info = "#{faces.length} profil yüzeyi, eksen: #{ax.is_a?(Sketchup::ConstructionLine) ? 'kılavuz çizgi' : 'çizgi'}. Sonuç yeni bir grup olur."
        dlg = UI::HtmlDialog.new(dialog_title: 'GD Tools — Revolve', preferences_key: 'GD_Tools_RevolveDialog',
                                 scrollable: false, resizable: false, width: 380, height: 310,
                                 style: UI::HtmlDialog::STYLE_DIALOG)
        dlg.set_html(dialog_html(settings, info))
        dlg.add_action_callback('cancel') { |_c| dlg.close }
        dlg.add_action_callback('ok') do |_c, json|
          d = JSON.parse(json.to_s)
          ang = d['angle'].to_s.tr(',', '.').to_f
          seg = d['seg'].to_s.to_i
          if ang <= 0 || ang > 360
            dlg.execute_script("showError('Açı 0 ile 360 arasında olmalı.')")
          elsif seg < 3 || seg > 720
            dlg.execute_script("showError('Segment sayısı 3 ile 720 arasında olmalı.')")
          else
            opts = { angle: ang, seg: seg, keep: d['keep'] ? true : false }
            Sketchup.write_default(PREF, 'angle', ang)
            Sketchup.write_default(PREF, 'seg', seg)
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
