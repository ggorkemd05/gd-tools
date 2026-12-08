# encoding: UTF-8
require 'sketchup.rb'
require 'json'

module GD
  module Tools
    # AutoCAD'den DXF olarak kaydedilen çizimdeki kat sayısı yazılarını
    # okur, her yazıyı içinde durduğu bina tabanıyla eşleştirir ve binayı
    # kat sayısı × kat yüksekliği kadar yükseltir.
    module Kat

      PREF = 'GK_YuzeyOlustur_Kat'.freeze
      KC = GD::Tools::KatCore

      def self.settings
        {
          floor_h: Sketchup.read_default(PREF, 'floor_h', 3.m.to_f).to_f,
          group:   Sketchup.read_default(PREF, 'group', true),
          sel:     Sketchup.read_default(PREF, 'sel', true),
          layers:  (JSON.parse(Sketchup.read_default(PREF, 'layers', '[]')) rescue [])
        }
      end

      # ----------------------------------------------------------------
      # Bina tabanları (yukarı/aşağı bakan yatay yüzeyler)
      # ----------------------------------------------------------------
      def self.footprints(items, base)
        faces = GD::Tools::Drape.collect_faces(items, base, [])
        out = []
        faces.each do |f, tr|
          n = f.normal.transform(tr)
          next unless n.valid?
          n.normalize!
          next if n.z.abs < 0.9
          to2 = ->(lp) { lp.vertices.map { |v| p = v.position.transform(tr); [p.x.to_f, p.y.to_f] } }
          out << {
            id: out.length, face: f, tr: tr,
            outer: to2.call(f.outer_loop),
            inners: f.loops.reject(&:outer?).map { |lp| to2.call(lp) }
          }
        end
        out
      end

      def self.bbox_of(items)
        xs = items.flat_map { |it| it[:outer].map { |p| p[0] } }
        ys = items.flat_map { |it| it[:outer].map { |p| p[1] } }
        return nil if xs.empty?
        [xs.min, ys.min, xs.max, ys.max]
      end

      # ----------------------------------------------------------------
      # Yükseltme
      # ----------------------------------------------------------------
      def self.zscale(tr)
        Geom::Vector3d.new(0, 0, 1).transform(tr).length.to_f
      end

      # Bir çokgen yüzey ekler; delikleri açar. Oluşan yüzeyi döndürür.
      def self.add_poly(ge, pts, holes)
        f = (ge.add_face(pts) rescue nil)
        return nil unless f
        holes.each do |hp|
          hf = (ge.add_face(hp) rescue nil)
          hf.erase! if hf && hf.valid? && hf != f
        end
        f.valid? ? f : nil
      end

      def self.inside_2d?(pt, outer, holes)
        KC.point_in_poly?(pt, outer) && holes.none? { |h| KC.point_in_poly?(pt, h) }
      end

      # Tabandan kapalı bir kütle kurar (taban + tavan + yan duvarlar).
      # Push/pull kullanılmaz; her yüzey tek tek oluşturulup dışa bakacak
      # şekilde çevrilir.
      def self.build_solid(ents, outer, holes, h)
        up = Geom::Vector3d.new(0, 0, h)
        g  = ents.add_group
        ge = g.entities
        o2 = outer.map { |p| [p.x.to_f, p.y.to_f] }
        h2 = holes.map { |hp| hp.map { |p| [p.x.to_f, p.y.to_f] } }

        bottom = add_poly(ge, outer, holes)
        if bottom.nil?
          g.erase!
          return nil
        end
        bottom.reverse! if bottom.normal.z > 0
        top = add_poly(ge, outer.map { |p| p.offset(up) }, holes.map { |hp| hp.map { |p| p.offset(up) } })
        top.reverse! if top && top.normal.z < 0

        ([outer] + holes).each do |lp|
          n = lp.length
          lp.each_with_index do |a, k|
            b = lp[(k + 1) % n]
            next if a.distance(b).to_f < 0.001
            f = (ge.add_face(a, b, b.offset(up), a.offset(up)) rescue nil)
            next unless f
            nv = f.normal
            eps = [a.distance(b).to_f * 0.01, 0.05].min
            mx = (a.x.to_f + b.x.to_f) / 2.0 + nv.x * eps
            my = (a.y.to_f + b.y.to_f) / 2.0 + nv.y * eps
            f.reverse! if inside_2d?([mx, my], o2, h2)
          end
        end
        g
      end

      # Tabanı ayrı bir grupta push/pull ile yükseltir. Sonuç kapalı, içi
      # dolu bir kütle (solid) değilse grubu silip nil döndürür.
      def self.pushpull_solid(ents, outer, holes, h)
        g = ents.add_group
        ge = g.entities
        f = add_poly(ge, outer, holes)
        if f.nil?
          g.erase!
          return nil
        end
        f = ge.grep(Sketchup::Face).max_by(&:area)
        f.reverse! if f.normal.z < 0
        z0 = outer.map { |p| p.z.to_f }.min
        begin
          f.pushpull(h)
        rescue StandardError
          nil
        end
        bb = g.bounds
        tall = (bb.max.z.to_f - z0 - h).abs < [h * 0.01, 0.5].max && (bb.min.z.to_f - z0).abs < 0.5
        solid = (g.manifold? rescue ge.grep(Sketchup::Face).length >= outer.length + 2)
        return g if tall && solid
        g.erase!
        nil
      end

      def self.raise_face(fp, height, as_group, floors)
        face = fp[:face]
        return false unless face.valid?
        zs = zscale(fp[:tr])
        h = zs > 1e-9 ? height / zs : height
        ents  = face.parent.entities
        outer = face.outer_loop.vertices.map(&:position)
        holes = face.loops.reject(&:outer?).map { |lp| lp.vertices.map(&:position) }
        mat   = face.material || face.back_material
        layer = face.layer

        g = pushpull_solid(ents, outer, holes, h)
        g ||= build_solid(ents, outer, holes, h) # push/pull kütle vermezse yedek
        return false unless g
        g.entities.grep(Sketchup::Face).each { |f| f.material = mat } if mat
        g.layer = layer
        g.name = "Bina - #{fmt(floors)} kat"
        g.set_attribute('GK_Bina', 'kat', floors)

        # Eski düz taban yüzeyini ve boşta kalan çizgilerini kaldır
        edges = face.edges
        face.erase!
        ents.erase_entities(edges.select { |e| e.valid? && e.faces.empty? })

        g.explode unless as_group
        true
      end

      def self.fmt(v)
        v == v.to_i ? v.to_i.to_s : v.round(1).to_s
      end

      def self.run(items, dxf, opts)
        model = Sketchup.active_model
        texts = dxf[:texts].select { |t| t[:value] && opts[:layers].include?(t[:layer]) }
        if texts.empty?
          UI.messagebox('Seçilen katmanlarda sayı içeren yazı yok.')
          return
        end

        Sketchup.status_text = 'Bina tabanları toplanıyor...'
        fps = footprints(items, model.edit_transform)
        if fps.empty?
          UI.messagebox("Seçimde yatay bina tabanı (yüzey) bulunamadı.\n" \
                        'Önce "Yüzey oluştur" (Bina modu) ile tabanlara yüzey verin.')
          return
        end
        # Çizimi kaplayan dev yüzeyleri (dış çerçeve, zemin) bina sayma
        all_bb = bbox_of(fps)
        big = 0
        if all_bb && fps.length > 3
          tot = (all_bb[2] - all_bb[0]) * (all_bb[3] - all_bb[1])
          before = fps.length
          fps = fps.reject { |fp| KC.poly_area(fp[:outer]) > tot * 0.15 }
          big = before - fps.length
          fps.each_with_index { |fp, k| fp[:id] = k }
        end
        if fps.empty?
          UI.messagebox('Seçimde bina tabanı bulunamadı.')
          return
        end
        index = KC::PolyIndex.new(fps)

        Sketchup.status_text = 'Yazılar binalarla eşleştiriliyor...'
        al = KC.best_alignment(texts, index, dxf[:bbox], bbox_of(fps), dxf[:units])
        s, off, how = al
        hits = KC.match_texts(texts, index, s, off)
        matched = hits.count { |x| x }
        ratio = matched.to_f / texts.length
        if ratio < 0.3
          r = UI.messagebox("Yazıların sadece %#{(ratio * 100).round} kadarı bir binanın içine düştü.\n" \
                            "DXF ile SketchUp'taki çizim tam üst üste gelmiyor olabilir.\n\n" \
                            "Yine de devam edilsin mi?", MB_YESNO)
          return unless r == IDYES
        end

        per = Hash.new { |h, k| h[k] = [] }
        hits.each_with_index { |i, k| per[i] << texts[k][:value] if i }
        conflicts = per.count { |_i, vs| vs.uniq.length > 1 }
        if per.length < [texts.length * 0.3, 2].max
          r = UI.messagebox("#{texts.length} kat yazısı sadece #{per.length} binaya düştü.\n" \
                            "DXF ile SketchUp'taki çizim üst üste gelmiyor olabilir.\n\n" \
                            'Yine de devam edilsin mi?', MB_YESNO)
          return unless r == IDYES
        end

        raised = 0
        t0 = Time.now
        model.start_operation('Kat Sayısına Göre Yükselt', true)
        begin
          per.each_with_index do |(i, vs), n|
            floors = vs.max
            raised += 1 if raise_face(fps[i], floors * opts[:floor_h], opts[:group], floors)
            Sketchup.status_text = "Yükseltiliyor: #{n + 1}/#{per.length}" if n % 25 == 0
          end
          model.commit_operation
        rescue => err
          model.abort_operation
          Sketchup.status_text = ''
          UI.messagebox("Hata oluştu, işlem geri alındı:\n#{err.message}")
          return
        end
        Sketchup.status_text = ''

        missing = fps.each_index.reject { |i| per.key?(i) }
        if opts[:sel] && !missing.empty?
          model.selection.clear
          missing.each do |i|
            f = fps[i][:face]
            (model.selection.add(f) rescue nil) if f.valid?
          end
        end

        msg  = "#{raised} bina yükseltildi (#{(Time.now - t0).round(1)} sn).\n"
        msg += "Kat yüksekliği: #{opts[:floor_h].to_l}\n\n"
        msg += "• #{texts.length} kat yazısından #{matched} tanesi bir binaya eşleşti\n"
        msg += "• Yazılar #{per.length} farklı binaya dağıldı\n"
        msg += "• Hizalama: #{how} (ölçek #{s.round(4)})\n"
        msg += "• Çizimi kaplayan #{big} büyük yüzey bina sayılmadı\n" if big > 0
        msg += "• #{conflicts} binada birden fazla farklı sayı vardı, en büyüğü kullanıldı\n" if conflicts > 0
        unless missing.empty?
          msg += "• #{missing.length} binada kat yazısı bulunamadı"
          msg += opts[:sel] ? " (seçili halde bırakıldı)\n" : "\n"
        end
        msg += "\nHer bina ayrı bir grup; kat sayısı grubun adında yazıyor." if opts[:group]
        UI.messagebox(msg)
      end

      # ----------------------------------------------------------------
      # Pencere
      # ----------------------------------------------------------------
      def self.layer_stats(dxf)
        st = {}
        dxf[:texts].each do |t|
          s = (st[t[:layer]] ||= { n: 0, num: 0, samples: [] })
          s[:n] += 1
          next unless t[:value]
          s[:num] += 1
          s[:samples] << t[:raw] if s[:samples].length < 4 && !s[:samples].include?(t[:raw])
        end
        st.sort_by { |_k, v| -v[:num] }
      end

      def self.dialog_html(stats, s, file)
        h = GD::Tools.method(:h)
        remembered = s[:layers]
        rows = stats.map do |name, v|
          on = if remembered.any? { |l| stats.any? { |n, _| n == l } }
                 remembered.include?(name)
               else
                 v[:num] > 0 && v[:num] >= v[:n] * 0.6
               end
          sample = v[:samples].empty? ? 'sayı yok' : v[:samples].join(', ')
          %(<label class="lay"><input type="checkbox" class="ly" value="#{h.call(name)}"#{on ? ' checked' : ''}>) +
            %(<span class="ln">#{h.call(name)}</span><span class="ls">#{v[:num]}/#{v[:n]} · #{h.call(sample)}</span></label>)
        end.join("\n")
        g1 = s[:group] ? ' checked' : ''
        g2 = s[:sel] ? ' checked' : ''
        <<-HTML
<!DOCTYPE html>
<html><head><meta charset="utf-8">
<style>
  * { box-sizing: border-box; }
  body { margin: 0; padding: 16px 20px 12px; font: 13px -apple-system, "Segoe UI", sans-serif;
         background: #ececec; color: #222; display: flex; flex-direction: column; height: 100vh; }
  .row { display: flex; align-items: center; justify-content: space-between; padding: 6px 0; cursor: pointer; }
  input[type=text] { width: 120px; padding: 4px 6px; font-size: 13px; border: 1px solid #aaa; border-radius: 4px; }
  input[type=checkbox] { width: 16px; height: 16px; flex: none; }
  .file { font-size: 11px; color: #666; margin-bottom: 8px; word-break: break-all; }
  .hint { font-size: 11px; color: #666; margin: 2px 0 6px; line-height: 1.4; }
  .lays { flex: 1; overflow-y: auto; background: #fff; border: 1px solid #ccc; border-radius: 6px; padding: 4px 8px; min-height: 90px; }
  .lay { display: flex; align-items: center; gap: 8px; padding: 5px 0; border-bottom: 1px solid #eee; cursor: pointer; }
  .lay:last-child { border-bottom: none; }
  .ln { font-weight: 600; white-space: nowrap; }
  .ls { color: #777; font-size: 11px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .err { color: #c0392b; font-size: 12px; min-height: 14px; }
  .btns { display: flex; justify-content: flex-end; gap: 10px; margin-top: 12px; }
  button { padding: 6px 18px; font-size: 13px; border-radius: 6px; border: 1px solid #aaa; background: #fff; cursor: pointer; }
  button.ok { background: #2f7cf6; color: #fff; border-color: #2f7cf6; }
  .footer { padding-top: 10px; text-align: center; font-size: 11px; color: #888; }
</style></head>
<body>
  <div class="file">#{h.call(file)}</div>
  <label class="row"><span>Kat yüksekliği</span><input type="text" id="fh" value="#{h.call(s[:floor_h].to_l.to_s)}"></label>
  <div class="err" id="err"></div>
  <div class="hint">Kat sayısının yazdığı katman(lar)ı işaretleyin (sayılı yazı / toplam · örnekler):</div>
  <div class="lays">#{rows.empty? ? '<div class="hint">DXF\'te yazı bulunamadı.</div>' : rows}</div>
  <label class="row"><span>Her bina ayrı grup olsun</span><input type="checkbox" id="grp"#{g1}></label>
  <label class="row"><span>Yazısı olmayan binaları seç</span><input type="checkbox" id="sel"#{g2}></label>
  <div class="btns">
    <button onclick="sketchup.cancel()">Vazgeç</button>
    <button class="ok" onclick="ok()">Yükselt</button>
  </div>
  <div class="footer">Created by GD</div>
<script>
  var sent = false;
  function ok() {
    if (sent) return;
    var ls = [];
    document.querySelectorAll('.ly').forEach(function (c) { if (c.checked) ls.push(c.value); });
    if (!ls.length) { showError('En az bir katman seçin.'); return; }
    sent = true;
    sketchup.ok(JSON.stringify({ fh: document.getElementById('fh').value, layers: ls,
      group: document.getElementById('grp').checked, sel: document.getElementById('sel').checked }));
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
        items = model.selection.to_a.select do |e|
          e.is_a?(Sketchup::Face) || e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
        end
        if items.empty?
          r = UI.messagebox('Seçim boş. Aktif çizimdeki tüm bina tabanları kullanılsın mı?', MB_YESNO)
          return unless r == IDYES
          items = model.active_entities.to_a
        end

        last_dir = Sketchup.read_default(PREF, 'dir', '')
        path = UI.openpanel('Kat yazılarını içeren DXF dosyasını seçin', last_dir, 'DXF|*.dxf||')
        return unless path
        Sketchup.write_default(PREF, 'dir', File.dirname(path))

        Sketchup.status_text = 'DXF okunuyor...'
        dxf = begin
          KC.parse_dxf(path)
        rescue => err
          Sketchup.status_text = ''
          UI.messagebox("DXF okunamadı:\n#{err.message}")
          return
        end
        Sketchup.status_text = ''
        if dxf[:texts].empty?
          UI.messagebox("DXF dosyasında yazı bulunamadı.\n\n" \
                        "Kat yazıları AutoCAD'de bir blok içindeyse, DXF olarak kaydetmeden önce " \
                        'blokları patlatın (EXPLODE).')
          return
        end

        s = settings
        stats = layer_stats(dxf)
        dlg = UI::HtmlDialog.new(
          dialog_title: 'GD Tools — Kat Sayısına Göre Yükselt',
          preferences_key: 'GK_YuzeyOlustur_KatDialog',
          scrollable: false, resizable: true,
          width: 440, height: 520,
          style: UI::HtmlDialog::STYLE_DIALOG
        )
        dlg.set_html(dialog_html(stats, s, path))
        dlg.add_action_callback('cancel') { |_ctx| dlg.close }
        dlg.add_action_callback('ok') do |_ctx, json|
          data = JSON.parse(json.to_s)
          fh = GD::Tools.parse_length(data['fh'])
          if fh.nil? || fh <= 0
            dlg.execute_script("showError('Kat yüksekliği okunamadı. Örnek: 3 m')")
          else
            opts = { floor_h: fh, layers: data['layers'], group: data['group'] ? true : false,
                     sel: data['sel'] ? true : false }
            Sketchup.write_default(PREF, 'floor_h', fh)
            Sketchup.write_default(PREF, 'group', opts[:group])
            Sketchup.write_default(PREF, 'sel', opts[:sel])
            Sketchup.write_default(PREF, 'layers', JSON.generate(opts[:layers]))
            dlg.close
            GD::Tools.later { run(items, dxf, opts) }
          end
        end
        dlg.center
        dlg.show
      end

    end
  end
end
