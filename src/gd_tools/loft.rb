# encoding: UTF-8
require 'sketchup.rb'
require 'json'

module GD
  module Tools
    # Loft: iki ya da daha fazla profil yüzeyi arasında geçiş yapan katı
    # (Shapr3D "Loft"). Profiller farklı şekilde ve köşe sayısında olabilir;
    # dış sınırları eşit sayıda noktaya bölünüp bükülmeyecek şekilde
    # eşleştirilir. Üç ya da daha fazla profilde geçiş yumuşak olabilir.
    module Loft
      LC = GD::Tools::LoftCore
      PREF = 'GD_Tools_Loft'.freeze
      SOFT_COS = Math.cos(30.0 * Math::PI / 180.0)

      def self.a(p)
        [p.x.to_f, p.y.to_f, p.z.to_f]
      end

      def self.pt(v)
        Geom::Point3d.new(*v)
      end

      def self.settings
        {
          steps: Sketchup.read_default(PREF, 'steps', 8).to_i,
          smooth: Sketchup.read_default(PREF, 'smooth', true) ? true : false,
          keep: Sketchup.read_default(PREF, 'keep', false) ? true : false
        }
      end

      # Bağlı yüzleri tek profil say (ör. ortadan bölünmüş yüz); her profilin
      # dış sınırı tek halka olmalı. Dönüş: [[halka noktaları, yüzler], ...] ya da hata metni
      def self.profiles(faces)
        left = faces.dup
        out = []
        until left.empty?
          grp = [left.shift]
          i = 0
          while i < grp.length
            grp[i].edges.each do |e|
              e.faces.each do |g|
                next unless left.include?(g)
                grp << g
                left.delete(g)
              end
            end
            i += 1
          end
          set = {}
          grp.each { |f| set[f] = true }
          border = grp.flat_map(&:edges).uniq.select { |e| e.faces.count { |g| set[g] } == 1 }
          ring = loop_of(border)
          return 'Profillerden birinin dış sınırı tek parça değil (delikli ya da dağınık yüzey). Loft yalnızca dış sınırı kullanır; delikleri olan profil için önce delikleri kaldırın.' unless ring
          out << [ring.map { |v| a(v.position) }, grp]
        end
        out
      end

      # Kenarlardan tek kapalı halka çıkar (delikli profilde dış halkayı al)
      def self.loop_of(edges)
        adj = Hash.new { |h, k| h[k] = [] }
        edges.each { |e| adj[e.start] << e; adj[e.end] << e }
        return nil if adj.values.any? { |l| l.length != 2 }
        loops = []
        used = {}
        edges.each do |e0|
          next if used[e0]
          vs = [e0.start]
          cur = e0.start
          e = e0
          loop do
            used[e] = true
            cur = e.other_vertex(cur)
            break if cur == vs.first
            vs << cur
            e = adj[cur].find { |x| !used[x] }
            break unless e
          end
          loops << vs
        end
        return loops.first if loops.length == 1
        # Birden fazla halka: delikli profil -> en geniş halka dış sınırdır
        loops.max_by do |vs|
          b = Geom::BoundingBox.new
          vs.each { |v| b.add(v.position) }
          b.diagonal.to_f
        end
      end

      def self.parse(sel)
        faces = sel.grep(Sketchup::Face)
        return 'Hiçbir şey seçili değil.' if sel.empty?
        return 'Loft için en az iki profil yüzeyi seçin.' if faces.length < 2
        pr = profiles(faces)
        return pr if pr.is_a?(String)
        return 'Seçilen yüzler birbirine bağlı; tek bir profil sayılıyor. Loft için birbirinden ayrı en az iki profil seçin.' if pr.length < 2
        cents = pr.map { |r, _| LC.centroid(r) }
        pr = LC.order(cents).map { |i| pr[i] }
        pr
      end

      def self.build(dst, pr, opts)
        n = [pr.map { |r, _| r.length }.max, 24].max
        rs = pr.map { |r, _| LC.resample(r, n) }
        # Karşılıklı noktalar: her halkayı bir öncekine hizala
        (1...rs.length).each { |i| rs[i] = LC.align(rs[i - 1], rs[i]) }
        # Ara bölümler yalnızca yumuşak geçişte anlamlı; düz geçişte tek bant yeter
        steps = opts[:smooth] && rs.length > 2 ? [opts[:steps], 1].max : 1
        all = LC.rings(rs, steps, opts[:smooth])

        made = 0
        bad = 0
        (all.length - 1).times do |k|
          r0 = all[k]
          r1 = all[k + 1]
          n.times do |j|
            q = [r0[j], r0[(j + 1) % n], r1[(j + 1) % n], r1[j]].map { |v| pt(v) }
            f = (dst.add_face(q) rescue nil)
            if f
              made += 1
            else
              [[q[0], q[1], q[2]], [q[0], q[2], q[3]]].each do |t|
                if (dst.add_face(t) rescue nil) then made += 1 else bad += 1 end
              end
            end
          end
        end
        # Uç kapakları: ilk ve son profilin halkası (düzlemselse tek yüz)
        caps = []
        [all.first, all.last].each do |r|
          pts = r.map { |v| pt(v) }
          f = (dst.add_face(pts) rescue nil)
          if f
            caps << f
          else
            c = pt(LC.centroid(r))
            n.times do |j|
              t = (dst.add_face(c, pts[j], pts[(j + 1) % n]) rescue nil)
              caps << t if t
            end
          end
        end
        GD::Tools::Shell.orient_outward(dst)
        dst.grep(Sketchup::Edge).each do |e|
          fs = e.faces
          next unless fs.length == 2
          next if fs.any? { |f| caps.include?(f) } && !fs.all? { |f| caps.include?(f) }
          next unless fs[0].normal.dot(fs[1].normal) > SOFT_COS
          e.soft = true
          e.smooth = true
        end
        [made, bad]
      end

      def self.run(opts)
        model = Sketchup.active_model
        pr = parse(model.selection.to_a)
        return alert(pr) if pr.is_a?(String)
        model.start_operation('GD Tools: Loft', true)
        begin
          ents = model.active_entities
          grp = ents.add_group
          made, bad = build(grp.entities, pr, opts)
          if made.zero?
            model.abort_operation
            return UI.messagebox('Loft yüzeyi oluşturulamadı.')
          end
          unless opts[:keep]
            faces = pr.flat_map { |_, fs| fs }
            edges = faces.flat_map(&:edges).uniq
            ents.erase_entities(faces.select(&:valid?))
            loose = edges.select { |e| e.valid? && e.faces.empty? }
            ents.erase_entities(loose) unless loose.empty?
          end
          model.commit_operation
          model.selection.clear
          model.selection.add(grp)
          solid = grp.manifold? rescue false
          msg  = "Loft tamamlandı: #{pr.length} profil#{opts[:smooth] && pr.length > 2 ? ', yumuşak geçiş' : ''}.\n"
          msg += "• Sonuç yeni bir grup, #{solid ? 'kapalı bir katı' : 'katı değil (profiller birbirini kesiyor olabilir)'}\n"
          msg += "• #{bad} parça kurulamadı\n" if bad > 0
          msg += "\nCtrl+Z ile geri alınır."
          UI.messagebox(msg)
        rescue => e
          model.abort_operation
          UI.messagebox("Loft başarısız oldu, işlem geri alındı:\n#{e.message}")
        end
      end

      def self.alert(why)
        UI.messagebox("#{why}\n\nLoft için:\n" \
                      "• Geçiş yapılacak profil yüzeylerini Shift ile sırayla seçin (en az iki)\n" \
                      "• Profiller farklı yüksekliklerde / konumlarda, farklı şekillerde olabilir (kare → daire gibi)\n\n" \
                      'Profiller konumlarına göre bir uçtan diğerine sıralanır.')
        nil
      end

      def self.start
        pr = parse(Sketchup.active_model.selection.to_a)
        return alert(pr) if pr.is_a?(String)
        s = settings
        h = GD::Tools.method(:h)
        info = "#{pr.length} profil arasında geçiş yapılacak. Sonuç yeni bir grup olur."
        html = <<-HTML
<!DOCTYPE html>
<html><head><meta charset="utf-8">
<style>
  * { box-sizing: border-box; }
  body { margin: 0; padding: 16px 20px 12px; font: 13px -apple-system, "Segoe UI", sans-serif;
         background: #ececec; color: #222; display: flex; flex-direction: column; min-height: 100vh; }
  .info { font-size: 12px; color: #555; margin-bottom: 10px; line-height: 1.4; }
  .row { display: flex; align-items: center; justify-content: space-between; padding: 7px 0; }
  input[type=text] { width: 100px; padding: 4px 6px; font-size: 13px; border: 1px solid #aaa; border-radius: 4px; }
  .err { color: #c0392b; font-size: 12px; min-height: 14px; }
  .btns { display: flex; justify-content: flex-end; gap: 10px; margin-top: 14px; }
  button { padding: 6px 18px; font-size: 13px; border-radius: 6px; border: 1px solid #aaa; background: #fff; cursor: pointer; }
  button.ok { background: #2f7cf6; color: #fff; border-color: #2f7cf6; }
  .footer { margin-top: auto; padding-top: 12px; text-align: center; font-size: 11px; color: #888; }
</style></head>
<body>
  <div class="info">#{h.call(info)}</div>
  <label class="row"><span>Ara bölüm (her geçişte)</span><input type="text" id="steps" value="#{s[:steps]}"></label>
  <label class="row"><span>Yumuşak geçiş (3+ profil)</span><input type="checkbox" id="smooth"#{s[:smooth] ? ' checked' : ''}></label>
  <label class="row"><span>Profilleri koru</span><input type="checkbox" id="keep"#{s[:keep] ? ' checked' : ''}></label>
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
    sketchup.ok(JSON.stringify({ steps: document.getElementById('steps').value,
      smooth: document.getElementById('smooth').checked, keep: document.getElementById('keep').checked }));
  }
  function showError(m) { sent = false; document.getElementById('err').textContent = m; }
  document.addEventListener('keydown', function (e) {
    if (e.key === 'Enter') ok();
    if (e.key === 'Escape') sketchup.cancel();
  });
</script>
</body></html>
        HTML
        dlg = UI::HtmlDialog.new(dialog_title: 'GD Tools — Loft', preferences_key: 'GD_Tools_LoftDialog',
                                 scrollable: false, resizable: false, width: 380, height: 300,
                                 style: UI::HtmlDialog::STYLE_DIALOG)
        dlg.set_html(html)
        dlg.add_action_callback('cancel') { |_c| dlg.close }
        dlg.add_action_callback('ok') do |_c, json|
          d = JSON.parse(json.to_s)
          steps = d['steps'].to_s.to_i
          if steps < 1 || steps > 100
            dlg.execute_script("showError('Ara bölüm 1 ile 100 arasında olmalı.')")
          else
            opts = { steps: steps, smooth: d['smooth'] ? true : false, keep: d['keep'] ? true : false }
            opts.each { |k, v| Sketchup.write_default(PREF, k.to_s, v) }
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
