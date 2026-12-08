# encoding: UTF-8
require 'sketchup.rb'
require 'json'

module GD
  module Tools
    # Shapr3D tarzı Fillet (yuvarlatma) / Chamfer (pah kırma).
    # Seçili kenarlar katı (solid) bir grubun içindeyse, her kenar için
    # kesit profili hesaplanır, bu profil kenar boyunca uzatılıp bir "kesici"
    # (dışbükey kenar) ya da "dolgu" (içbükey kenar) katısı yapılır ve
    # SketchUp'ın katı araçlarıyla (Solid Tools) gövdeden çıkarılır / eklenir.
    module Fillet
      M    = GD::Tools::FilletMath
      PREF = 'GD_Tools_Fillet'.freeze
      EPS  = 0.2.mm.to_f

      # --------------------------------------------------------------
      # Küçük yardımcılar (eklentiden bağımsız çalışsın diye burada)
      # --------------------------------------------------------------
      def self.h(s)
        s.to_s.gsub('&', '&amp;').gsub('<', '&lt;').gsub('>', '&gt;').gsub('"', '&quot;')
      end

      def self.parse_length(str)
        str = str.to_s.strip
        begin
          str.to_l.to_f
        rescue StandardError
          begin
            str.tr(',', '.').to_l.to_f
          rescue StandardError
            nil
          end
        end
      end

      # Windows'ta tek seferlik zamanlayıcı mesaj kutusunda tekrar tetiklenir;
      # bu yüzden blok bir kez çalışır.
      def self.later(delay = 0.1, &blk)
        fired = false
        id = nil
        id = UI.start_timer(delay, false) do
          UI.stop_timer(id) if id
          next if fired
          fired = true
          blk.call
        end
      end

      def self.a(p)
        [p.x.to_f, p.y.to_f, p.z.to_f]
      end
      def self.pt(v)
        Geom::Point3d.new(v[0], v[1], v[2])
      end

      def self.settings
        {
          mode: Sketchup.read_default(PREF, 'mode', 'fillet') == 'chamfer' ? :chamfer : :fillet,
          size: Sketchup.read_default(PREF, 'size', 2.cm.to_f).to_f,
          segs: Sketchup.read_default(PREF, 'segs', 10).to_i
        }
      end

      # --------------------------------------------------------------
      # Kenarları ve kesit verilerini topla (dünya koordinatında)
      # --------------------------------------------------------------
      def self.pick_edges(sel)
        es = sel.grep(Sketchup::Edge)
        sel.grep(Sketchup::Face).each { |f| es.concat(f.edges) }
        es.uniq.select do |e|
          e.faces.length == 2 && !e.soft? && !e.smooth? &&
            !e.faces[0].normal.parallel?(e.faces[1].normal)
        end
      end

      # Yüzeyin içine doğru, kenara dik yön
      def self.into_face(face, e, d)
        u = face.normal * d # çapraz çarpım
        u.normalize!
        mid = Geom.linear_combination(0.5, e.start.position, 0.5, e.end.position)
        step = [e.length.to_f * 0.01, 1.mm.to_f].min
        test = mid.offset(u, step)
        inside = (face.classify_point(test) & (Sketchup::Face::PointInside | Sketchup::Face::PointOnEdge)) != 0
        inside ? u : u.reverse
      end

      ON_FACE = Sketchup::Face::PointInside | Sketchup::Face::PointOnEdge | Sketchup::Face::PointOnVertex

      def self.edge_job(e, opts, wtr)
        f1, f2 = e.faces
        a0 = e.start.position
        b0 = e.end.position
        d = b0 - a0
        return [nil, 'sıfır uzunluk'] unless d.valid?
        d.normalize!
        u1 = into_face(f1, e, d)
        u2 = into_face(f2, e, d)
        n1 = a(f1.normal)
        n2 = a(f2.normal)
        profs = [a0, b0].map do |p|
          M.profile(a(p), n1, n2, a(u1), a(u2), opts[:mode], opts[:size], opts[:segs])
        end
        return [nil, 'hesaplanamadı'] if profs.any?(&:nil?)
        # Teğet noktaları yüzeylerin içinde mi? (yarıçap / mesafe çok büyükse değil)
        fits = profs.all? do |pr|
          (f1.classify_point(pt(pr[:t1])) & ON_FACE) != 0 && (f2.classify_point(pt(pr[:t2])) & ON_FACE) != 0
        end
        return [nil, 'ölçü bu kenar için çok büyük'] unless fits

        # Uçlarda kesicinin ne kadar uzatılacağı (yalnızca dışbükey kenarda).
        # Uçtaki yüzeyler kenar yönünde dışarı bakıyorsa (köşe, ya da daha
        # önce verilmiş bir fillet/pah yüzeyi) ötesinde kesilmesi gereken
        # köşe parçası kalabilir: kesici nesnenin sınırına kadar uzatılır.
        # Uçtaki yüzey kenara doğru bakıyorsa (duvara dayanan kenar) uzatılmaz.
        ext = [EPS, EPS]
        if profs[0][:convex]
          bb = e.parent.bounds
          [[e.start, a0, d.reverse, 0], [e.end, b0, d, 1]].each do |v, p, out, k|
            ends = v.faces - [f1, f2]
            next if ends.empty?
            next unless ends.all? { |f| f.normal.dot(out) > 0.05 }
            tl = [M.len(M.sub(profs[0][:t1], a(a0))), M.len(M.sub(profs[0][:t2], a(a0)))].max
            ext[k] = [box_exit(p, out, bb), tl * 10.0].min + EPS
          end
        end
        wscale = Geom::Vector3d.new(d.x, d.y, d.z).transform(wtr).length.to_f

        # Kesit profilini (tampon payıyla) ve ekseni dünya koordinatına taşı
        padded = M.pad(profs[0], n1, n2, EPS)
        to_w = ->(v) { a(pt(v).transform(wtr)) }
        dw = a(Geom::Vector3d.new(d.x, d.y, d.z).transform(wtr).normalize)
        lenw = (pt(a(b0)).transform(wtr) - pt(a(a0)).transform(wtr)).length.to_f
        job = {
          convex: profs[0][:convex],
          prof: padded.map { |v| to_w.call(v) },
          d: dw, len: lenw, ext: ext.map { |x| x * wscale },
          center: profs[0][:center] && to_w.call(profs[0][:center]),
          r: opts[:size] * Geom::Vector3d.new(1, 0, 0).transform(wtr).length.to_f
        }
        [job, nil]
      end

      # --------------------------------------------------------------
      # Kesici / dolgu katısı
      # --------------------------------------------------------------
      # Seçili ve yuvarlatılacak 3 dışbükey kenarın buluştuğu köşeler.
      # Her biri için küre merkezi ve köşe kutusu (dünya koordinatında).
      def self.corner_jobs(pairs, opts, wtr)
        by_v = Hash.new { |h, k| h[k] = [] }
        pairs.each do |e, j|
          next unless j[:convex]
          [e.start, e.end].each { |v| by_v[v] << e }
        end
        scale = Geom::Vector3d.new(1, 0, 0).transform(wtr).length.to_f
        out = []
        by_v.each do |v, es|
          next unless es.length == 3
          faces = es.flat_map(&:faces).uniq
          next unless faces.length == 3
          cr = M.corner(a(v.position), faces.map { |f| a(f.normal) }, opts[:size])
          next unless cr
          to_w = ->(q) { a(pt(q).transform(wtr)) }
          nw = faces.map { |f| a(f.normal.transform(wtr).normalize) }
          out << { c: to_w.call(cr[:c]), r: opts[:size] * scale, n: nw,
                   box: M.corner_box(cr).map { |q| to_w.call(q) } }
        end
        out
      end

      # Dışbükey bir çokyüzlüyü (kutu, küre) yüzey yüzey kurar ve tüm
      # yüzeyleri dışa çevirir.
      def self.orient_out(g, center)
        cpt = pt(center)
        g.entities.grep(Sketchup::Face).each do |f|
          f.reverse! if f.normal.dot(f.bounds.center - cpt) < 0
        end
      end

      def self.build_box(ents, pts8, inv)
        q = pts8.map { |v| pt(v).transform(inv) }
        g = ents.add_group
        ge = g.entities
        # Köşe sırası: indeks = 4a + 2b + c  (a, b, c ∈ {0, 1})
        [[0, 1, 3, 2], [4, 5, 7, 6], [0, 1, 5, 4], [2, 3, 7, 6], [0, 2, 6, 4], [1, 3, 7, 5]].each do |ix|
          ge.add_face(ix.map { |i| q[i] })
        end
        c = pts8.transpose.map { |xs| xs.sum / 8.0 }
        orient_out(g, a(pt(c).transform(inv)))
        g.manifold? ? g : (g.erase! && nil)
      end

      # Küre dilimleri kenar silindirleriyle hizalı: kutup ekseni n3, 0°
      # boylamı n1 yönünde. Dik köşede küre ile silindirler sınır
      # düzlemlerinde aynı noktalardan geçer, arada şerit kalmaz.
      def self.build_sphere(ents, c_w, r, segs, inv, ns = nil)
        nlat = [segs * 2, 8].max
        nlon = [segs * 4, 16].max
        if ns
          w = M.unit(ns[2])
          u = M.unit(M.sub(ns[0], M.mul(w, M.dot(ns[0], w))))
          v = M.cross(w, u)
          v = M.mul(v, -1.0) if M.dot(v, ns[1]) < 0
        else
          u = [1.0, 0.0, 0.0]
          v = [0.0, 1.0, 0.0]
          w = [0.0, 0.0, 1.0]
        end
        sp = lambda do |th, ph|
          d = M.add(M.add(M.mul(u, Math.sin(th) * Math.cos(ph)), M.mul(v, Math.sin(th) * Math.sin(ph))), M.mul(w, Math.cos(th)))
          pt(M.add(c_w, M.mul(d, r))).transform(inv)
        end
        g = ents.add_group
        ge = g.entities
        rings = (1...nlat).map { |i| (0...nlon).map { |k| sp.call(Math::PI * i / nlat, 2 * Math::PI * k / nlon) } }
        top = sp.call(0.0, 0.0)
        bot = sp.call(Math::PI, 0.0)
        nlon.times do |k|
          k2 = (k + 1) % nlon
          ge.add_face(top, rings[0][k], rings[0][k2])
          ge.add_face(bot, rings[-1][k2], rings[-1][k])
          (0...(rings.length - 1)).each do |i|
            ge.add_face(rings[i][k], rings[i + 1][k], rings[i + 1][k2], rings[i][k2])
          end
        end
        orient_out(g, a(pt(c_w).transform(inv)))
        g.manifold? ? g : (g.erase! && nil)
      end

      # Köşe parçası: köşe kutusu eksi küre
      def self.build_corner_cutter(ents, cj, segs, inv)
        box = build_box(ents, cj[:box], inv)
        return nil unless box
        sph = build_sphere(ents, cj[:c], cj[:r], segs, inv, cj[:n])
        unless sph
          box.erase!
          return nil
        end
        sph.subtract(box) # kutu - küre
      end

      # Noktadan verilen yönde sınır kutusunun dışına çıkma mesafesi
      def self.box_exit(p, dir, bb)
        mn = bb.min
        mx = bb.max
        t = Float::INFINITY
        [[p.x, dir.x, mn.x, mx.x], [p.y, dir.y, mn.y, mx.y], [p.z, dir.z, mn.z, mx.z]].each do |pp, dd, lo, hi|
          pp = pp.to_f
          dd = dd.to_f
          if dd > 1e-9
            t = [t, (hi.to_f - pp) / dd].min
          elsif dd < -1e-9
            t = [t, (lo.to_f - pp) / dd].min
          end
        end
        t.finite? && t > 0 ? t : 0.0
      end

      # ext: [başta, sonda] uzatma
      def self.build_prism(ents, prof_w, d, len, ext, ptr_inv)
        start = prof_w.map { |v| M.sub(v, M.mul(d, ext[0])) }
        total = len + ext[0] + ext[1]
        g = ents.add_group
        cap = g.entities.add_face(start.map { |v| pt(v).transform(ptr_inv) })
        return nil unless cap
        dl = Geom::Vector3d.new(*M.mul(d, total)).transform(ptr_inv)
        dist = dl.length.to_f
        dist = -dist if cap.normal.dot(dl) < 0
        cap.pushpull(dist)
        return g if g.manifold?
        g.erase!
        nil
      end

      # Yuvarlatma yüzeylerindeki çizgileri yumuşat: silindir yüzeyleri
      # (eksene r uzaklıkta) ve köşe küreleri (merkeze r uzaklıkta) üzerinde
      # kalan, iki yüzeyi arasında 30°'den az kırılma olan çizgiler.
      def self.soften_round(res, jobs, corners, ptr)
        tr = ptr * res.transformation
        ents = res.definition.entities
        cos_lim = Math.cos(30.0 * Math::PI / 180.0)
        on_round = lambda do |q|
          jobs.any? do |j|
            j[:center] && (M.dist_to_line(q, j[:center], j[:d]) - j[:r]).abs <= j[:r] * 0.03 + EPS * 2
          end || corners.any? do |cj|
            (M.len(M.sub(q, cj[:c])) - cj[:r]).abs <= cj[:r] * 0.03 + EPS * 2
          end
        end
        ents.grep(Sketchup::Edge).each do |e|
          next unless e.faces.length == 2
          f1, f2 = e.faces
          next if f1.normal.dot(f2.normal) < cos_lim
          p = a(e.start.position.transform(tr))
          q = a(e.end.position.transform(tr))
          next unless on_round.call(p) && on_round.call(q)
          e.soft = true
          e.smooth = true
        end
      end

      # --------------------------------------------------------------
      # Ana işlem
      # --------------------------------------------------------------
      def self.run(opts)
        model = Sketchup.active_model
        unless Sketchup.is_pro?
          UI.messagebox("Fillet / Chamfer, SketchUp Pro'nun katı araçlarını (Solid Tools) kullanır.\n" \
                        'Bu sürümde katı araçları yok.')
          return
        end
        edges = pick_edges(model.selection.to_a)
        if edges.empty?
          UI.messagebox("Yuvarlatılacak kenar bulunamadı.\n\n" \
                        "Katı grubun içine çift tıklayıp girin, kenarları (ya da yüzeyleri) seçin, sonra aracı çalıştırın.\n" \
                        'Yumuşatılmış (smooth) ve düz yüzey içindeki kenarlar atlanır.')
          return
        end

        wtr = model.edit_transform
        jobs = []
        skipped = Hash.new(0)
        pairs = []
        edges.each do |e|
          job, why = edge_job(e, opts, wtr)
          if job
            jobs << job
            pairs << [e, job]
          else
            skipped[why] += 1
          end
        end
        corners = opts[:mode] == :fillet ? corner_jobs(pairs, opts, wtr) : []
        if jobs.empty?
          UI.messagebox("Hiçbir kenar işlenemedi:\n" + skipped.map { |k, v| "• #{v} kenar: #{k}" }.join("\n"))
          return
        end

        # Grubun içindeysek gruptan çık; değilse bağlı geometriyi gruplayacağız
        path = model.active_path
        target = path && !path.empty? ? path.last : nil
        loose = target.nil? ? edges.first.all_connected : nil
        model.close_active if target

        model.start_operation('GD Tools: ' + (opts[:mode] == :chamfer ? 'Chamfer' : 'Fillet'), true)
        begin
          ents = model.active_entities
          target ||= ents.add_group(loose)
          ptr = model.edit_transform
          inv = ptr.inverse
          unless target.manifold?
            model.abort_operation
            UI.messagebox("Kenarların ait olduğu nesne kapalı bir katı (solid) değil.\n" \
                          'Fillet / Chamfer için katı bir grup ya da bileşen gerekir (Entity Info\'da "Solid Group" yazmalı).')
            return
          end
          name  = target.name
          layer = target.layer
          mat   = target.material

          done = 0
          failed = 0
          done_c = 0
          failed_c = 0
          jobs.sort_by { |j| j[:convex] ? 0 : 1 }.each_with_index do |j, i|
            Sketchup.status_text = "#{opts[:mode] == :chamfer ? 'Chamfer' : 'Fillet'}: #{i + 1}/#{jobs.length}"
            prism = build_prism(target.parent.entities, j[:prof], j[:d], j[:len], j[:convex] ? j[:ext] : [0.0, 0.0], inv)
            unless prism
              failed += 1
              next
            end
            res = j[:convex] ? prism.subtract(target) : target.union(prism)
            if res
              target = res
              done += 1
            else
              prism.erase! if prism.valid?
              failed += 1
            end
          end
          corners.each do |cj|
            Sketchup.status_text = 'Fillet: köşeler...'
            cutter = build_corner_cutter(target.parent.entities, cj, opts[:segs], inv)
            res = cutter && cutter.subtract(target)
            if res
              target = res
              done_c += 1
            else
              cutter.erase! if cutter && cutter.valid?
              failed_c += 1
            end
          end
          target.name = name
          target.layer = layer
          target.material = mat if mat
          soften_round(target, jobs, corners, ptr) if opts[:mode] == :fillet
          model.commit_operation
          model.selection.clear
          model.selection.add(target) if target.valid?

          msg  = "#{done} kenar #{opts[:mode] == :chamfer ? 'pah kırıldı' : 'yuvarlatıldı'} " \
                 "(#{opts[:size].to_l}#{opts[:mode] == :fillet ? ", #{opts[:segs]} parça" : ''}).\n"
          msg += "• #{done_c} köşe küresel olarak yuvarlatıldı\n" if done_c > 0
          msg += "• #{failed} kenarda katı işlem başarısız oldu\n" if failed > 0
          msg += "• #{failed_c} köşede küresel yuvarlatma başarısız oldu\n" if failed_c > 0
          skipped.each { |k, v| msg += "• #{v} kenar atlandı: #{k}\n" }
          msg += "\nCtrl+Z ile geri alınır."
          UI.messagebox(msg)
        rescue => err
          model.abort_operation
          UI.messagebox("Hata oluştu, işlem geri alındı:\n#{err.message}")
        ensure
          Sketchup.status_text = ''
        end
      end

      # --------------------------------------------------------------
      # Pencere
      # --------------------------------------------------------------
      def self.dialog_html(s, count)
        f = s[:mode] == :fillet
        <<-HTML
<!DOCTYPE html>
<html><head><meta charset="utf-8">
<style>
  * { box-sizing: border-box; }
  body { margin: 0; padding: 16px 20px 12px; font: 13px -apple-system, "Segoe UI", sans-serif;
         background: #ececec; color: #222; display: flex; flex-direction: column; min-height: 100vh; }
  .info { font-size: 12px; color: #555; margin-bottom: 10px; }
  .seg { display: flex; background: #dcdcdc; border-radius: 8px; padding: 3px; margin-bottom: 12px; }
  .seg label { flex: 1; text-align: center; padding: 7px 0; border-radius: 6px; cursor: pointer; font-weight: 600; color: #555; }
  .seg input { display: none; }
  .seg input:checked + span { color: #111; }
  .seg label.on { background: #fff; box-shadow: 0 1px 2px rgba(0,0,0,.15); }
  .row { display: flex; align-items: center; justify-content: space-between; padding: 7px 0; }
  input[type=text], input[type=number] { width: 120px; padding: 4px 6px; font-size: 13px; border: 1px solid #aaa; border-radius: 4px; }
  .hint { font-size: 11px; color: #777; line-height: 1.4; margin-top: 4px; }
  .err { color: #c0392b; font-size: 12px; min-height: 14px; }
  .btns { display: flex; justify-content: flex-end; gap: 10px; margin-top: 14px; }
  button { padding: 6px 18px; font-size: 13px; border-radius: 6px; border: 1px solid #aaa; background: #fff; cursor: pointer; }
  button.ok { background: #2f7cf6; color: #fff; border-color: #2f7cf6; }
  .footer { margin-top: auto; padding-top: 12px; text-align: center; font-size: 11px; color: #888; }
</style></head>
<body>
  <div class="info">#{count} kenar seçili</div>
  <div class="seg">
    <label><input type="radio" name="mode" value="fillet"#{f ? ' checked' : ''} onchange="upd()"><span>Fillet (yuvarlat)</span></label>
    <label><input type="radio" name="mode" value="chamfer"#{f ? '' : ' checked'} onchange="upd()"><span>Chamfer (pah)</span></label>
  </div>
  <label class="row"><span id="lbl">#{f ? 'Yarıçap' : 'Pah mesafesi'}</span><input type="text" id="size" value="#{h(s[:size].to_l.to_s)}"></label>
  <label class="row" id="segrow"#{f ? '' : ' style="display:none"'}><span>Yay parça sayısı</span><input type="number" id="segs" min="2" max="48" value="#{s[:segs]}"></label>
  <div class="err" id="err"></div>
  <div class="hint">Dışbükey kenarlar gövdeden kesilir, iç köşeler doldurulur. Kenarlar katı (solid) bir grubun içinde olmalı.</div>
  <div class="btns">
    <button onclick="sketchup.cancel()">Vazgeç</button>
    <button class="ok" onclick="ok()">Uygula</button>
  </div>
  <div class="footer">Created by GD</div>
<script>
  var sent = false;
  function mode() { return document.querySelector('input[name=mode]:checked').value; }
  function upd() {
    var f = mode() === 'fillet';
    document.querySelectorAll('.seg label').forEach(function (l) {
      l.className = l.querySelector('input').checked ? 'on' : '';
    });
    document.getElementById('lbl').textContent = f ? 'Yarıçap' : 'Pah mesafesi';
    document.getElementById('segrow').style.display = f ? '' : 'none';
  }
  function ok() {
    if (sent) return;
    sent = true;
    sketchup.ok(JSON.stringify({ mode: mode(), size: document.getElementById('size').value,
                                 segs: document.getElementById('segs').value }));
  }
  function showError(m) { sent = false; document.getElementById('err').textContent = m; }
  upd();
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
        count = pick_edges(model.selection.to_a).length
        if count.zero?
          UI.messagebox("Önce yuvarlatılacak kenarları seçin.\n\n" \
                        'Katı grubun içine çift tıklayıp girin, kenarları (Shift ile birden fazla) ya da ' \
                        'bir yüzeyi seçin (yüzeyin tüm kenarları alınır).')
          return
        end
        dlg = UI::HtmlDialog.new(
          dialog_title: 'GD Tools — Fillet / Chamfer',
          preferences_key: 'GD_Tools_FilletDialog',
          scrollable: false, resizable: false,
          width: 380, height: 360,
          style: UI::HtmlDialog::STYLE_DIALOG
        )
        dlg.set_html(dialog_html(settings, count))
        dlg.add_action_callback('cancel') { |_ctx| dlg.close }
        dlg.add_action_callback('ok') do |_ctx, json|
          data = JSON.parse(json.to_s)
          size = parse_length(data['size'])
          segs = data['segs'].to_i
          if size.nil? || size <= 0
            dlg.execute_script("showError('Ölçü okunamadı. Örnek: 2 cm veya 15 mm')")
          else
            opts = { mode: data['mode'] == 'chamfer' ? :chamfer : :fillet, size: size, segs: segs.clamp(2, 48) }
            Sketchup.write_default(PREF, 'mode', opts[:mode].to_s)
            Sketchup.write_default(PREF, 'size', size)
            Sketchup.write_default(PREF, 'segs', opts[:segs])
            dlg.close
            later { run(opts) }
          end
        end
        dlg.center
        dlg.show
      end
    end
  end
end
