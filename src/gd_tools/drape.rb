# encoding: UTF-8
require 'sketchup.rb'
require 'json'

module GD
  module Tools
    # Seçili düz yüzeylerin sınır çizgilerini doğrudan arazi modelinin
    # içine işler. Her çizgi, arazi üçgenlerinin kenarlarından bölünür ve
    # her parça bulunduğu üçgenin düzlemine tam oturtulur; böylece SketchUp
    # arazi yüzeylerini bu çizgilerden böler. Ayrı grup oluşturulmaz.
    module Drape

      PREF = 'GK_YuzeyOlustur_Drape'.freeze
      G = GD::Tools::Geo

      def self.settings
        {
          tol:  Sketchup.read_default(PREF, 'tol', 10.cm.to_f).to_f,
          mats: Sketchup.read_default(PREF, 'mats', true),
          hide: Sketchup.read_default(PREF, 'hide', true)
        }
      end

      # ----------------------------------------------------------------
      # Geometri toplama
      # ----------------------------------------------------------------
      def self.collect_faces(items, tr, out, visited = {})
        items.each do |e|
          case e
          when Sketchup::Face
            out << [e, tr]
          when Sketchup::Group, Sketchup::ComponentInstance
            collect_faces(e.definition.entities.to_a, tr * e.transformation, out, visited)
          end
        end
        out
      end

      def self.face_tris(face, tr)
        mesh = face.mesh(0)
        mesh.polygons.map do |poly|
          poly.map do |i|
            p = mesh.point_at(i.abs).transform(tr)
            [p.x.to_f, p.y.to_f, p.z.to_f]
          end
        end.select { |t| t.length == 3 }
      end

      def self.terrain_faces(ent, base)
        case ent
        when Sketchup::Group
          ent.make_unique if ent.definition.instances.length > 1
          collect_faces(ent.definition.entities.to_a, base * ent.transformation, [])
        when Sketchup::ComponentInstance
          collect_faces(ent.definition.entities.to_a, base * ent.transformation, [])
        when Sketchup::Face
          ent.all_connected.grep(Sketchup::Face).map { |f| [f, base] }
        when Sketchup::Edge
          f = ent.faces.first
          f ? f.all_connected.grep(Sketchup::Face).map { |x| [x, base] } : []
        else
          []
        end
      end

      # Arazinin üstten görünen üçgenleri + her üçgenin ait olduğu bağlam
      def self.terrain_tris(faces)
        tris = []
        ctx  = []
        faces.each do |f, tr|
          face_tris(f, tr).each do |t|
            pl = G.plane_of(t)
            len = Math.sqrt(pl[0]**2 + pl[1]**2 + pl[2]**2)
            next if len < 1e-9
            next if (pl[2] / len).abs < 0.05 # dikey yan yüzler
            tris << t
            ctx << [f.parent.entities, tr]
          end
        end
        keep = G.top_only(tris)
        keep_set = {}
        keep.each { |t| keep_set[t.object_id] = true }
        idx = tris.each_index.select { |i| keep_set[tris[i].object_id] }
        [idx.map { |i| tris[i] }, idx.map { |i| ctx[i] }]
      end

      def self.live_group(edges)
        h = {}
        edges.each { |e| (h[e.parent.entities] ||= []) << e if e.valid? }
        h
      end

      # Plan yüzeylerinin sınır kenarları (dünya koordinatında, tekrarsız)
      def self.plan_segments(plan)
        seen = {}
        segs = []
        plan.each do |face, tr|
          face.loops.each do |loop|
            loop.edges.each do |e|
              a = e.start.position.transform(tr)
              b = e.end.position.transform(tr)
              ka = [a.x.to_f.round(3), a.y.to_f.round(3)]
              kb = [b.x.to_f.round(3), b.y.to_f.round(3)]
              key = [ka, kb].sort
              next if seen[key]
              seen[key] = true
              segs << [[a.x.to_f, a.y.to_f], [b.x.to_f, b.y.to_f]]
            end
          end
        end
        segs
      end

      # ----------------------------------------------------------------
      # Ana işlem
      # ----------------------------------------------------------------
      def self.run(plan_items, terrain_ent, opts)
        model = Sketchup.active_model
        base  = model.edit_transform

        plan = collect_faces(plan_items, base, [])
        if plan.empty?
          UI.messagebox('Seçimde giydirilecek yüzey bulunamadı.')
          return
        end

        t0 = Time.now
        model.start_operation('Araziye Giydir', true)
        begin
          tfaces = terrain_faces(terrain_ent, base)
          plan_set = {}
          plan.each { |f, _| plan_set[f] = true }
          tfaces.reject! { |f, _| plan_set[f] }
          if tfaces.empty?
            model.abort_operation
            UI.messagebox('Tıklanan nesnede arazi yüzeyi bulunamadı.')
            return
          end

          Sketchup.status_text = 'Arazi hazırlanıyor...'
          tris, ctx = terrain_tris(tfaces)
          if tris.empty?
            model.abort_operation
            UI.messagebox('Arazide yukarı bakan yüzey bulunamadı.')
            return
          end
          grid   = G::TriGrid.new(tris)
          planes = tris.map { |t| G.plane_of(t) }
          inv    = {}

          # 1) Sınır çizgilerini araziye işle
          segs = plan_segments(plan)
          lines = 0
          new_edges = []
          segs.each_with_index do |(p, q), si|
            G.drape_segment(p, q, grid, planes).each do |i, a, b|
              ents, tr = ctx[i]
              it = (inv[tr.object_id] ||= tr.inverse)
              pa = Geom::Point3d.new(*a).transform(it)
              pb = Geom::Point3d.new(*b).transform(it)
              e = (ents.add_line(pa, pb) rescue nil)
              next unless e
              new_edges << e
              lines += 1
            end
            Sketchup.status_text = "Araziye işleniyor: #{si}/#{segs.length} çizgi" if si % 200 == 0
          end

          # İşlenen sınırlar görünür (sert) kalsın
          new_edges.each do |e|
            next unless e.valid?
            e.soft = false
            e.smooth = false
            e.hidden = false
          end

          # 1b) Onarım: ucu boşta kalan çizgileri en yakın çizgiye / arazi
          #     kenarına bağla (bağlantılar da araziye oturtulur)
          healed = 0
          open_left = 0
          yo = GD::Tools
          tr_of = {}
          ctx.each { |en, tr| tr_of[en] ||= tr }
          by_ents = live_group(new_edges)
          by_ents.each do |ents, nes|
            tr = tr_of[ents] || Geom::Transformation.new
            it = tr.inverse
            cell = yo.cell_size(nes, opts[:tol])
            3.times do |pass|
              Sketchup.status_text = "Onarılıyor (#{pass + 1}. tur)..."
              all = ents.grep(Sketchup::Edge)
              added, n = yo.close_gaps(ents, all, opts[:tol], cell, nes) do |a, b|
                wa = a.transform(tr)
                wb = b.transform(tr)
                res = G.drape_segment([wa.x.to_f, wa.y.to_f], [wb.x.to_f, wb.y.to_f], grid, planes, 0.0005).map do |i, p3, q3|
                  next nil unless ctx[i][0] == ents
                  (ents.add_line(Geom::Point3d.new(*p3).transform(it), Geom::Point3d.new(*q3).transform(it)) rescue nil)
                end.compact
                res = [(ents.add_line(a, b) rescue nil)].compact if res.empty?
                res.each { |e| e.soft = false; e.smooth = false; e.hidden = false }
                res
              end
              healed += n
              nes = yo.live(nes + added)
              break if n.zero?
            end
            open_left += nes.count { |e| e.vertices.any? { |v| v.edges.length == 1 } }
          end

          # 2) Plan yüzeylerinin malzemelerini araziye aktar
          painted = 0
          if opts[:mats]
            ptris = []
            pmat  = []
            plan.each do |face, tr|
              mat = face.material || face.back_material
              next unless mat
              face_tris(face, tr).each do |t|
                ptris << t.map { |x, y, _| [x, y, 0.0] }
                pmat << mat
              end
            end
            unless ptris.empty?
              pgrid = G::TriGrid.new(ptris)
              done = {}
              ctx.each do |ents, tr|
                next if done[ents]
                done[ents] = true
                ents.grep(Sketchup::Face).each do |f|
                  next if plan_set[f]
                  t = face_tris(f, tr).first
                  next unless t
                  pl = G.plane_of(t)
                  len = Math.sqrt(pl[0]**2 + pl[1]**2 + pl[2]**2)
                  next if len < 1e-9 || (pl[2] / len).abs < 0.05
                  c = [(t[0][0] + t[1][0] + t[2][0]) / 3.0, (t[0][1] + t[1][1] + t[2][1]) / 3.0]
                  j = pgrid.query([c]).find { |k| G.inside_tri?(ptris[k], c) }
                  next unless j
                  f.material = pmat[j]
                  painted += 1
                end
              end
            end
          end

          if opts[:hide]
            plan_items.each { |e| e.hidden = true if e.valid? && e.respond_to?(:hidden=) }
          end
          model.commit_operation

          Sketchup.status_text = ''
          msg  = "#{segs.length} sınır çizgisi araziye işlendi (#{lines} parça, #{(Time.now - t0).round(1)} sn).\n"
          msg += "#{painted} arazi yüzeyine malzeme aktarıldı.\n" if opts[:mats]
          msg += "#{healed} açık uç onarıldı.\n" if healed > 0
          if open_left > 0
            msg += "\n#{open_left} çizginin ucu hâlâ boşta (tolerans: #{opts[:tol].to_l}). " \
                   "Bölgeler birleşik kalırsa toleransı artırıp tekrar deneyin."
          end
          msg += "\nÇizgiler doğrudan arazi modelinin içine işlendi, ayrı grup oluşturulmadı."
          UI.messagebox(msg)
        rescue => err
          model.abort_operation
          Sketchup.status_text = ''
          UI.messagebox("Hata oluştu, işlem geri alındı:\n#{err.message}")
        end
      end

      # ----------------------------------------------------------------
      # Araziyi seçme aracı
      # ----------------------------------------------------------------
      class PickTool
        def initialize(plan_items, opts)
          @plan = plan_items
          @plan_set = {}
          plan_items.each { |e| @plan_set[e] = true }
          @opts = opts
        end

        def activate
          Sketchup.status_text = 'Araziye tıklayın (Esc: iptal)'
        end

        def deactivate(view)
          view.invalidate
        end

        def pick(x, y, view)
          ph = view.pick_helper
          ph.do_pick(x, y)
          all = (ph.all_picked rescue nil) || [ph.best_picked]
          all.compact.find { |e| !@plan_set[e] }
        end

        def onMouseMove(_flags, x, y, view)
          view.tooltip = pick(x, y, view) ? 'Arazi olarak seç' : ''
        end

        def onLButtonDown(_flags, x, y, view)
          ent = pick(x, y, view)
          return unless ent
          plan = @plan
          opts = @opts
          Sketchup.active_model.select_tool(nil)
          GD::Tools.later(0.05) { Drape.run(plan, ent, opts) }
        end

        def onCancel(_reason, _view)
          Sketchup.status_text = ''
          Sketchup.active_model.select_tool(nil)
        end
      end

      # ----------------------------------------------------------------
      # Ayar penceresi
      # ----------------------------------------------------------------
      def self.dialog_html(s)
        c1 = s[:mats] ? ' checked' : ''
        c2 = s[:hide] ? ' checked' : ''
        <<-HTML
<!DOCTYPE html>
<html><head><meta charset="utf-8">
<style>
  * { box-sizing: border-box; }
  body { margin: 0; padding: 18px 22px 12px; font: 13px -apple-system, "Segoe UI", sans-serif;
         background: #ececec; color: #222; display: flex; flex-direction: column; min-height: 100vh; }
  .row { display: flex; align-items: center; justify-content: space-between; padding: 7px 0; cursor: pointer; }
  input[type=checkbox] { width: 16px; height: 16px; }
  input[type=text] { width: 130px; padding: 4px 6px; font-size: 13px; border: 1px solid #aaa; border-radius: 4px; }
  .err { color: #c0392b; font-size: 12px; min-height: 14px; }
  .hint { font-size: 11px; color: #666; margin: -2px 0 6px; line-height: 1.4; }
  .btns { display: flex; justify-content: flex-end; gap: 10px; margin-top: 16px; }
  button { padding: 6px 18px; font-size: 13px; border-radius: 6px; border: 1px solid #aaa; background: #fff; cursor: pointer; }
  button.ok { background: #2f7cf6; color: #fff; border-color: #2f7cf6; }
  .footer { margin-top: auto; padding-top: 14px; text-align: center; font-size: 11px; color: #888; }
</style></head>
<body>
  <label class="row"><span>Onarım toleransı</span><input type="text" id="tol" value="#{GD::Tools.h(s[:tol].to_l.to_s)}"></label>
  <div class="hint">Araziye işlenen çizgilerde bu mesafeden kısa boşluklar kapatılır.</div>
  <div class="err" id="err"></div>
  <label class="row"><span>Malzemeleri araziye aktar</span><input type="checkbox" id="mats"#{c1}></label>
  <div class="hint">Düz yüzeylere verdiğiniz renkler arazide aynı bölgelere boyanır.</div>
  <label class="row"><span>Düz çizimi sonra gizle</span><input type="checkbox" id="hide"#{c2}></label>
  <div class="hint">Tamam'a bastıktan sonra araziye tıklayın.</div>
  <div class="btns">
    <button onclick="sketchup.cancel()">Vazgeç</button>
    <button class="ok" onclick="ok()">Tamam</button>
  </div>
  <div class="footer">Created by GD</div>
<script>
  var sent = false;
  function ok() {
    if (sent) return;
    sent = true;
    sketchup.ok(JSON.stringify({ tol: document.getElementById('tol').value,
                                 mats: document.getElementById('mats').checked,
                                 hide: document.getElementById('hide').checked }));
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
        plan_items = model.selection.to_a.select do |e|
          e.is_a?(Sketchup::Face) || e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
        end
        if plan_items.empty?
          UI.messagebox("Önce araziye giydirilecek yüzeyleri (ya da onları içeren grubu) seçin,\n" \
                        'sonra bu komutu çalıştırıp araziye tıklayın.')
          return
        end

        dlg = UI::HtmlDialog.new(
          dialog_title: 'GD Tools — Araziye Giydir',
          preferences_key: 'GK_YuzeyOlustur_DrapeDialog2',
          scrollable: false, resizable: false,
          width: 360, height: 360,
          style: UI::HtmlDialog::STYLE_DIALOG
        )
        dlg.set_html(dialog_html(settings))
        dlg.add_action_callback('cancel') { |_ctx| dlg.close }
        dlg.add_action_callback('ok') do |_ctx, json|
          data = JSON.parse(json.to_s)
          tol = GD::Tools.parse_length(data['tol'])
          if tol.nil? || tol <= 0
            dlg.execute_script("showError('Tolerans okunamadı. Örnek: 10 cm')")
          else
            opts = { tol: tol, mats: data['mats'] ? true : false, hide: data['hide'] ? true : false }
            opts.each { |k, v| Sketchup.write_default(PREF, k.to_s, v) }
            dlg.close
            model.select_tool(PickTool.new(plan_items, opts))
          end
        end
        dlg.center
        dlg.show
      end

    end
  end
end
