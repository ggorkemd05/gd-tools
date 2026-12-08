# encoding: UTF-8
require 'sketchup.rb'
require 'json'

module GD
  module Tools
    # Temizle: içeride kalan / gereksiz geometriyi siler.
    #  1) Üst üste / iç içe yüzeyler: aynı düzlemde biri diğerinin içinde
    #     kalıyorsa dıştaki (büyük) yüzey silinir, içteki kalır. Birebir
    #     kopya yüzeylerden biri silinir.
    #  2) İç yüzeyler: bir kütlenin içinde kalan bölme yüzeyleri (her
    #     kenarı 3 ya da daha fazla yüzeye bağlı olan yüzeyler).
    #  3) Gereksiz çizgiler: aynı düzlemde, aynı malzemeli iki yüzeyi
    #     ayıran çizgiler (silinince yüzeyler birleşir).
    #  4) Boşta kalan çizgiler: hiçbir yüzeye bağlı olmayan çizgiler.
    #  5) Kullanılmayan bileşen / malzeme / etiketleri temizle (isteğe bağlı).
    module Cleanup

      PREF = 'GD_Tools_Cleanup'.freeze
      KC = GD::Tools::KatCore
      TOL = 1.mm.to_f
      OPTIONS = [
        [:overlap, 'Üst üste / iç içe yüzeyleri temizle', true,
         'Aynı düzlemde biri diğerinin içinde kalan yüzeylerden hangisinin silineceğini aşağıdan seçin. Birebir kopyalardan biri her zaman silinir.'],
        [:inner,   'Kütlelerin içinde kalan yüzeyleri sil', true,
         'Bir kütlenin içini bölen, dışarıdan görünmeyen yüzeyler.'],
        [:coplanar, 'Aynı düzlemdeki gereksiz çizgileri sil', true,
         'Aynı düzlemde ve aynı malzemedeki iki yüzeyi ayıran çizgiler; yüzeyler birleşir.'],
        [:free,    'Boşta kalan çizgileri sil', true,
         'Hiçbir yüzeye bağlı olmayan çizgiler (yüzey içinde kalan, dışarıda sallanan).'],
        [:purge,   'Kullanılmayanları temizle (purge)', false,
         'Modelde kullanılmayan bileşen, malzeme ve etiketler.']
      ].freeze

      def self.settings
        h = OPTIONS.map { |k, _l, d, _h| [k, Sketchup.read_default(PREF, k.to_s, d)] }.to_h
        h[:overlap_mode] = Sketchup.read_default(PREF, 'overlap_mode', 'outer') == 'inner' ? :inner : :outer
        h[:overlap_tol] = Sketchup.read_default(PREF, 'overlap_tol', 5.cm.to_f).to_f
        h
      end

      # ----------------------------------------------------------------
      # Kapsam: seçim (gruplara girerek) ya da tüm aktif çizim
      # ----------------------------------------------------------------
      # Her bağlam: { ents:, tr:, only: nil | Hash(entity => true) }
      def self.contexts(model)
        sel = model.selection.to_a
        base = model.edit_transform
        out = []
        seen = {}
        walk = lambda do |items, tr|
          items.each do |e|
            next unless e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
            d = e.definition
            next if seen[d]
            seen[d] = true
            t = tr * e.transformation
            out << { ents: d.entities, tr: t, only: nil }
            walk.call(d.entities.to_a, t)
          end
        end
        if sel.empty?
          out << { ents: model.active_entities, tr: base, only: nil }
          walk.call(model.active_entities.to_a, base)
        else
          loose = sel.select { |e| e.is_a?(Sketchup::Face) || e.is_a?(Sketchup::Edge) }
          unless loose.empty?
            only = {}
            loose.each do |e|
              only[e] = true
              (e.is_a?(Sketchup::Face) ? e.edges : e.faces).each { |x| only[x] = true }
            end
            # Seçili yüzeylerin üzerinde duran (bağlı olmayan) çizgileri de kapsa
            sfaces = loose.grep(Sketchup::Face)
            unless sfaces.empty?
              model.active_entities.grep(Sketchup::Edge).each do |e|
                next if only[e]
                only[e] = true if e.vertices.all? { |v| on_any_face?(v.position, sfaces) }
              end
            end
            out << { ents: model.active_entities, tr: base, only: only }
          end
          walk.call(sel, base)
        end
        out
      end

      ON_FACE = Sketchup::Face::PointInside | Sketchup::Face::PointOnVertex | Sketchup::Face::PointOnEdge

      def self.on_any_face?(pt, faces)
        faces.any? do |f|
          bb = f.bounds
          mn = bb.min
          mx = bb.max
          next false if pt.x.to_f < mn.x.to_f - TOL || pt.x.to_f > mx.x.to_f + TOL ||
                        pt.y.to_f < mn.y.to_f - TOL || pt.y.to_f > mx.y.to_f + TOL ||
                        pt.z.to_f < mn.z.to_f - TOL || pt.z.to_f > mx.z.to_f + TOL
          q = pt.project_to_plane(f.plane)
          next false if pt.distance(q).to_f > TOL
          (f.classify_point(q) & ON_FACE) != 0
        end
      end

      def self.in_scope?(ctx, e)
        ctx[:only].nil? || ctx[:only][e]
      end

      def self.faces_of(ctx)
        ctx[:ents].grep(Sketchup::Face).select { |f| in_scope?(ctx, f) }
      end

      def self.edges_of(ctx)
        ctx[:ents].grep(Sketchup::Edge).select { |e| in_scope?(ctx, e) }
      end

      # ----------------------------------------------------------------
      # 1) Üst üste / iç içe yüzeyler
      # ----------------------------------------------------------------
      def self.interior_point(face, tr)
        mesh = face.mesh(0)
        poly = mesh.polygons.first
        return nil unless poly
        pts = poly.map { |i| mesh.point_at(i.abs).transform(tr) }
        Geom::Point3d.new(pts.sum { |p| p.x.to_f } / 3.0, pts.sum { |p| p.y.to_f } / 3.0, pts.sum { |p| p.z.to_f } / 3.0)
      end

      # Kütleye ait olmayan, düz tabaka halindeki yüzey mi?
      def self.sheet?(f)
        n = f.normal
        f.edges.all? { |e| e.faces.all? { |g| g == f || g.normal.parallel?(n) } }
      end

      # mode: :outer -> dıştaki (büyük) yüzey silinir, içteki kalır
      #       :inner -> içteki (küçük) yüzey silinir, dıştaki kalır
      def self.overlap_marks(ctxs, mode = :outer, tol = 5.cm.to_f)
        cos_tol = Math.cos(3.0 * Math::PI / 180.0) # en fazla ~3° eğiklik
        items = []
        ctxs.each do |ctx|
          tr = ctx[:tr]
          faces_of(ctx).each do |f|
            n = f.normal.transform(tr)
            next unless n.valid?
            n.normalize!
            pts = f.outer_loop.vertices.map { |v| v.position.transform(tr) }
            next if pts.length < 3
            bb = Geom::BoundingBox.new
            pts.each { |p| bb.add(p) }
            items << { face: f, tr: tr, n: n, pts: pts, bb: bb, sheet: sheet?(f),
                       area: f.area * area_scale(tr, n) }
          end
        end
        return [] if items.length < 2

        # x ekseni boyunca süpürerek kutuları çakışan çiftleri bul
        order = items.each_index.sort_by { |i| items[i][:bb].min.x.to_f }
        pairs = []
        order.each_with_index do |i, oi|
          a = items[i]
          amax = a[:bb].max.x.to_f + tol
          ((oi + 1)...order.length).each do |oj|
            b = items[order[oj]]
            break if b[:bb].min.x.to_f > amax
            next unless boxes_touch?(a[:bb], b[:bb], tol)
            dot = a[:n].dot(b[:n])
            next unless dot.abs >= cos_tol
            # Zıt yönlü yüzeyler (sırt sırta) yalnızca ikisi de düz tabakaysa;
            # böylece bitişik kütlelerin ortak duvarlarına dokunulmaz
            next if dot < 0 && !(a[:sheet] && b[:sheet])
            big, small = a[:area] >= b[:area] ? [a, b] : [b, a]
            next unless contains?(big, small, tol)
            dup = (big[:area] - small[:area]).abs <= small[:area] * 0.005
            pairs << [big, small, dup]
          end
        end

        marks = {}
        pairs.each do |big, small, dup|
          if dup
            marks[big[:face]] = true unless marks[small[:face]]
          elsif mode == :inner
            marks[small[:face]] = true
          else
            marks[big[:face]] = true
          end
        end
        marks.keys
      end

      def self.area_scale(tr, n)
        # Grup ölçeklenmişse yüzey alanını dünya ölçüsüne yaklaştır
        x = Geom::Vector3d.new(1, 0, 0).transform(tr).length.to_f
        y = Geom::Vector3d.new(0, 1, 0).transform(tr).length.to_f
        z = Geom::Vector3d.new(0, 0, 1).transform(tr).length.to_f
        (x * y * z) / [[x, y, z].max, 1e-9].max
      rescue StandardError
        1.0
      end

      def self.boxes_touch?(a, b, tol)
        a.min.x.to_f <= b.max.x.to_f + tol && b.min.x.to_f <= a.max.x.to_f + tol &&
          a.min.y.to_f <= b.max.y.to_f + tol && b.min.y.to_f <= a.max.y.to_f + tol &&
          a.min.z.to_f <= b.max.z.to_f + tol && b.min.z.to_f <= a.max.z.to_f + tol
      end

      # Küçük yüzey, büyük yüzeyin düzlemine tol kadar yakın ve
      # (düzleme izdüşümünde) onun sınırı içinde mi?
      def self.contains?(big, small, tol)
        n = big[:n]
        o = big[:pts].first
        plane_d = lambda { |p| (p - o).dot(n).abs }
        return false unless small[:pts].all? { |p| plane_d.call(p) <= tol }
        ax = n.axes
        u = ax[0]
        v = ax[1]
        to2 = lambda { |p| w = p - o; [w.dot(u), w.dot(v)] }
        bpoly = big[:pts].map { |p| to2.call(p) }
        ip = interior_point(small[:face], small[:tr])
        return false unless ip && KC.point_in_poly?(to2.call(ip), bpoly)
        small[:pts].all? do |p|
          q = to2.call(p)
          KC.point_in_poly?(q, bpoly) || KC.dist_to_poly(q, bpoly) <= tol
        end
      end

      # Bir yüzey, bir başka yüzeyin deliğini tam olarak dolduruyorsa o
      # dıştaki yüzeyi ve deliğin döngüsünü (loop) döndürür.
      def self.hole_owner(face)
        ring = face.outer_loop.edges
        return nil if ring.empty?
        cands = ring.first.faces - [face]
        cands.each do |big|
          big.loops.each do |lp|
            next if lp.outer?
            les = lp.edges
            return [big, lp] if les.length == ring.length && (les - ring).empty?
          end
        end
        nil
      end

      # Yüzeyi delikleri olmadan / belirtilen delikleriyle yeniden kurar
      def self.rebuild_face(ents, info)
        nf = (ents.add_face(info[:outer]) rescue nil)
        return false unless nf
        info[:holes].each do |pts|
          hf = (ents.add_face(pts) rescue nil)
          hf.erase! if hf && hf.valid? && hf != nf
        end
        unless nf.valid?
          p0 = info[:outer].first
          nf = ents.grep(Sketchup::Face).select { |f| f.vertices.any? { |v| v.position == p0 } }.max_by(&:area)
          return false unless nf
        end
        nf.reverse! if nf.valid? && nf.normal.dot(info[:normal]) < 0
        nf.material = info[:mat] if nf.valid?
        nf.back_material = info[:back] if nf.valid?
        nf.layer = info[:layer] if nf.valid?
        true
      end

      # İşaretli yüzeyleri siler, geride çizgi / delik bırakmaz.
      # Silinen yüzey aynı gruptaki bir yüzeyin deliğini dolduruyorsa,
      # o dıştaki yüzey delik olmadan yeniden kurulur (kapanır).
      # Onarılan yüzey sayısını döndürür.
      def self.erase_overlaps(marks)
        doomed = {}
        marks.each { |f| doomed[f] = true }

        # Kapanacak dıştaki yüzeylerin planı (silmeden önce)
        plans = {}
        marks.each do |f|
          owner = hole_owner(f)
          next unless owner
          big, lp = owner
          next if doomed[big]
          pl = (plans[big] ||= { big: big, fill: [] })
          pl[:fill] << lp
        end
        infos = plans.values.map do |pl|
          big = pl[:big]
          keep_holes = big.loops.reject { |lp| lp.outer? || pl[:fill].include?(lp) }
          # Kalan delikler başka (silinmeyen) bir yüzeyle doluysa güvenle
          # kurulamaz; o yüzeye dokunma
          busy = keep_holes.any? { |lp| lp.edges.any? { |e| (e.faces - [big]).any? { |g| !doomed[g] } } }
          # Kapanacak deliğin çizgileri başka geometriye (duvar vb.) bağlıysa
          # onları silemeyiz; o yüzeye dokunma
          busy ||= pl[:fill].any? { |lp| lp.edges.any? { |e| (e.faces - [big]).any? { |g| !doomed[g] } } }
          next nil if busy
          {
            ents: big.parent.entities, big: big,
            outer: big.outer_loop.vertices.map(&:position),
            holes: keep_holes.map { |lp| lp.vertices.map(&:position) },
            fill_edges: pl[:fill].flat_map(&:edges),
            normal: big.normal, mat: big.material, back: big.back_material, layer: big.layer
          }
        end.compact

        # Silinen yüzeylerin çizgilerini hatırla
        edges = marks.flat_map(&:edges).uniq
        marks.group_by(&:parent).each { |par, fs| par.entities.erase_entities(fs.select(&:valid?)) }

        healed = 0
        infos.each do |info|
          es = info[:fill_edges].select(&:valid?)
          info[:ents].erase_entities(es) unless es.empty? # dıştaki yüzey de gider
          healed += 1 if rebuild_face(info[:ents], info)
        end

        # Silinen yüzeylerden boşta kalan çizgiler
        edges.select { |e| e.valid? && e.faces.empty? }.group_by(&:parent).each do |par, es|
          par.entities.erase_entities(es)
        end
        healed
      end

      # ----------------------------------------------------------------
      # 2) İç yüzeyler  3) Gereksiz çizgiler  4) Boşta çizgiler
      # ----------------------------------------------------------------
      def self.inner_faces(ctx)
        faces_of(ctx).select { |f| f.edges.all? { |e| e.faces.length > 2 } }
      end

      COS_FLAT = Math.cos(0.5 * Math::PI / 180.0)

      def self.same_look?(a, b)
        a.material == b.material && (a.back_material.nil? || b.back_material.nil? || a.back_material == b.back_material)
      end

      # Gereksiz çizgiler: [birleştirilecek, sadece gizlenecek] listeleri.
      # Tam aynı düzlemdeyse çizgi silinip yüzeyler birleşir. Çok küçük
      # (<1 mm, <0,5°) sapma varsa silmek iki yüzeyi de yok edeceği için
      # çizgi yumuşatılıp gizlenir.
      def self.coplanar_edges(ctx)
        merge = []
        soften = []
        edges_of(ctx).each do |e|
          next unless e.faces.length == 2
          a, b = e.faces
          next if a == b
          dot = a.normal.dot(b.normal)
          next if dot.abs < COS_FLAT
          dev = b.vertices.map { |vx| vx.position.distance_to_plane(a.plane).to_f }.max
          next if dev > TOL
          if dot > 0
            next unless same_look?(a, b)
          else
            # Ters çevrili yüzey: çevrilince malzemeleri eşleşiyor mu?
            next unless a.material == b.back_material || (a.material.nil? && b.back_material.nil?)
          end
          if dev < 0.001 && dot.abs > 0.999999
            merge << e
          else
            soften << e
          end
        end
        [merge, soften]
      end

      def self.free_edges(ctx)
        edges_of(ctx).select { |e| e.faces.empty? }
      end

      # ----------------------------------------------------------------
      # Ana işlem
      # ----------------------------------------------------------------
      def self.run(opts)
        model = Sketchup.active_model
        ctxs = contexts(model)
        st = Hash.new(0)
        t0 = Time.now
        model.start_operation('GD Tools: Temizle', true)
        begin
          if opts[:overlap]
            Sketchup.status_text = 'Üst üste yüzeyler aranıyor...'
            marks = overlap_marks(ctxs, opts[:overlap_mode], opts[:overlap_tol] || 5.cm.to_f).select(&:valid?)
            st[:overlap] = marks.length
            st[:healed] = erase_overlaps(marks)
          end
          if opts[:inner]
            Sketchup.status_text = 'İç yüzeyler siliniyor...'
            ctxs.each do |ctx|
              fs = inner_faces(ctx)
              ctx[:ents].erase_entities(fs) unless fs.empty?
              st[:inner] += fs.length
            end
          end
          if opts[:coplanar]
            Sketchup.status_text = 'Gereksiz çizgiler siliniyor...'
            ctxs.each do |ctx|
              merge, soften = coplanar_edges(ctx)
              merge.each do |e|
                next unless e.valid? && e.faces.length == 2
                a, b = e.faces
                if a.normal.dot(b.normal) < 0
                  # Ters yüzeyi, görünüşünü koruyarak çevir
                  fm = b.material
                  bm = b.back_material
                  b.reverse!
                  b.material = bm
                  b.back_material = fm
                end
                e.erase!
                st[:coplanar] += 1
              end
              soften.each do |e|
                next unless e.valid?
                e.soft = true
                e.smooth = true
                st[:softened] += 1
              end
            end
          end
          if opts[:free]
            Sketchup.status_text = 'Boşta kalan çizgiler siliniyor...'
            ctxs.each do |ctx|
              es = free_edges(ctx)
              ctx[:ents].erase_entities(es) unless es.empty?
              st[:free] += es.length
            end
          end
          if opts[:purge]
            st[:defs] = model.definitions.length
            st[:mats] = model.materials.length
            st[:tags] = model.layers.length
            model.definitions.purge_unused
            model.materials.purge_unused
            model.layers.purge_unused
            st[:defs] -= model.definitions.length
            st[:mats] -= model.materials.length
            st[:tags] -= model.layers.length
          end
          model.commit_operation
        rescue => err
          model.abort_operation
          Sketchup.status_text = ''
          UI.messagebox("Hata oluştu, işlem geri alındı:\n#{err.message}")
          return
        end
        Sketchup.status_text = ''

        msg  = "Temizlik bitti (#{(Time.now - t0).round(1)} sn).\n\n"
        msg += "• #{st[:overlap]} üst üste / iç içe yüzey silindi (#{opts[:overlap_mode] == :inner ? 'içtekiler' : 'dıştakiler'})\n" if opts[:overlap]
        msg += "• #{st[:healed]} dıştaki yüzeyde kalan delik kapatıldı\n" if opts[:overlap] && st[:healed] > 0
        msg += "• #{st[:inner]} kütle içinde kalan yüzey silindi\n" if opts[:inner]
        msg += "• #{st[:coplanar]} gereksiz çizgi silindi (yüzeyler birleşti)\n" if opts[:coplanar]
        msg += "• #{st[:softened]} çizgi gizlendi (yüzeyler neredeyse aynı düzlemde, silinemez)\n" if opts[:coplanar] && st[:softened] > 0
        msg += "• #{st[:free]} boşta kalan çizgi silindi\n" if opts[:free]
        if opts[:purge]
          msg += "• Kullanılmayan: #{st[:defs]} bileşen, #{st[:mats]} malzeme, #{st[:tags]} etiket silindi\n"
        end
        msg += "\nKapsam: #{model.selection.empty? ? 'tüm çizim' : 'seçim'} (#{ctxs.length} bağlam). Ctrl+Z ile geri alınır."
        UI.messagebox(msg)
      end

      # ----------------------------------------------------------------
      # Pencere
      # ----------------------------------------------------------------
      def self.dialog_html(s, scope_text)
        h = GD::Tools.method(:h)
        outer_sel = s[:overlap_mode] == :inner ? '' : ' selected'
        inner_sel = s[:overlap_mode] == :inner ? ' selected' : ''
        rows = OPTIONS.map do |k, label, _d, hint|
          r = %(<label class="row"><span><b>#{h.call(label)}</b><br><small>#{h.call(hint)}</small></span>) +
              %(<input type="checkbox" id="#{k}"#{s[k] ? ' checked' : ''}></label>)
          if k == :overlap
            r += %(<div class="sub"><span>Silinecek yüzey</span><select id="overlap_mode">) +
                 %(<option value="outer"#{outer_sel}>Dıştaki (büyük) — içteki kalsın</option>) +
                 %(<option value="inner"#{inner_sel}>İçteki (küçük) — dıştaki kalsın</option></select></div>) +
                 %(<div class="sub"><span>Çakışma toleransı<br><small>Bu kadar kaymış / hafif eğik yüzeyler de üst üste sayılır</small></span>) +
                 %(<input type="text" id="overlap_tol" value="#{h.call(s[:overlap_tol].to_l.to_s)}"></div>)
          end
          r
        end.join("\n")
        <<-HTML
<!DOCTYPE html>
<html><head><meta charset="utf-8">
<style>
  * { box-sizing: border-box; }
  body { margin: 0; padding: 16px 20px 12px; font: 13px -apple-system, "Segoe UI", sans-serif;
         background: #ececec; color: #222; display: flex; flex-direction: column; min-height: 100vh; }
  .scope { font-size: 12px; color: #555; margin-bottom: 8px; }
  .row { display: flex; align-items: center; justify-content: space-between; gap: 12px; padding: 8px 0;
         border-bottom: 1px solid #ddd; cursor: pointer; }
  .row b { font-weight: 600; }
  .row small { color: #777; font-size: 11px; line-height: 1.35; }
  input[type=checkbox] { width: 16px; height: 16px; flex: none; }
  .sub { display: flex; align-items: center; justify-content: space-between; gap: 10px; padding: 6px 0 8px 14px;
         border-bottom: 1px solid #ddd; font-size: 12px; color: #444; }
  .sub small { color: #777; font-size: 11px; }
  input[type=text] { width: 100px; padding: 3px 6px; font-size: 12px; border: 1px solid #aaa; border-radius: 4px; }
  select { font-size: 12px; padding: 3px 4px; border: 1px solid #aaa; border-radius: 4px; background: #fff; }
  .btns { display: flex; justify-content: flex-end; gap: 10px; margin-top: 14px; }
  button { padding: 6px 18px; font-size: 13px; border-radius: 6px; border: 1px solid #aaa; background: #fff; cursor: pointer; }
  button.ok { background: #2f7cf6; color: #fff; border-color: #2f7cf6; }
  .footer { margin-top: auto; padding-top: 12px; text-align: center; font-size: 11px; color: #888; }
</style></head>
<body>
  <div class="scope">Kapsam: #{h.call(scope_text)}</div>
  #{rows}
  <div class="btns">
    <button onclick="sketchup.cancel()">Vazgeç</button>
    <button class="ok" onclick="ok()">Temizle</button>
  </div>
  <div class="footer">Created by GD</div>
<script>
  var sent = false;
  function ok() {
    if (sent) return;
    var d = {};
    #{OPTIONS.map { |k, *| "d['#{k}'] = document.getElementById('#{k}').checked;" }.join(' ')}
    d['overlap_mode'] = document.getElementById('overlap_mode').value;
    d['overlap_tol'] = document.getElementById('overlap_tol').value;
    sent = true;
    sketchup.ok(JSON.stringify(d));
  }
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
        scope = model.selection.empty? ? 'seçim yok, tüm çizim temizlenecek' : "seçili #{model.selection.length} öğe (grupların içi dahil)"
        dlg = UI::HtmlDialog.new(
          dialog_title: 'GD Tools — Temizle',
          preferences_key: 'GD_Tools_CleanupDialog',
          scrollable: false, resizable: false,
          width: 480, height: 580,
          style: UI::HtmlDialog::STYLE_DIALOG
        )
        dlg.set_html(dialog_html(settings, scope))
        dlg.add_action_callback('cancel') { |_ctx| dlg.close }
        dlg.add_action_callback('ok') do |_ctx, json|
          data = JSON.parse(json.to_s)
          opts = OPTIONS.map { |k, *| [k, data[k.to_s] ? true : false] }.to_h
          opts.each { |k, v| Sketchup.write_default(PREF, k.to_s, v) }
          opts[:overlap_mode] = data['overlap_mode'] == 'inner' ? :inner : :outer
          tol = GD::Tools.parse_length(data['overlap_tol'])
          opts[:overlap_tol] = tol && tol > 0 ? tol : 5.cm.to_f
          Sketchup.write_default(PREF, 'overlap_tol', opts[:overlap_tol])
          Sketchup.write_default(PREF, 'overlap_mode', opts[:overlap_mode].to_s)
          dlg.close
          GD::Tools.later { run(opts) }
        end
        dlg.center
        dlg.show
      end

    end
  end
end
