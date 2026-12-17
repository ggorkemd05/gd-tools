# encoding: UTF-8
require 'sketchup.rb'
require 'json'

module GD
  module Tools

    PREF = 'GK_YuzeyOlustur'.freeze
    EPS  = 0.001 # inç — SketchUp'ın iç toleransı civarı

    # ------------------------------------------------------------------
    # Ayarlar
    # ------------------------------------------------------------------
    def self.settings
      {
        tol:   Sketchup.read_default(PREF, 'tol', 5.mm.to_f).to_f,
        split: Sketchup.read_default(PREF, 'split', true),
        gaps:  Sketchup.read_default(PREF, 'gaps', true),
        stubs: Sketchup.read_default(PREF, 'stubs', true),
        flat:  Sketchup.read_default(PREF, 'plane', true),
        bld:   Sketchup.read_default(PREF, 'bld', false),
        holes: Sketchup.read_default(PREF, 'holes', true)
      }
    end

    OPTIONS = [
      [:bld,   'Bina modu (her şekil kendi Z\'sinde)'],
      [:split, 'Kesişen çizgileri böl'],
      [:gaps,  'Küçük boşlukları kapat'],
      [:stubs, 'Kısa taşmaları sil'],
      [:flat,  'Tek düzleme oturt'],
      [:holes, 'Delikli yüzeyler (yollar)']
    ].freeze

    # Windows'ta tek seferlik zamanlayıcı, içinde mesaj kutusu açılınca
    # durmayıp tekrar tekrar çalışır (SketchUp hatası). Bu yüzden blok
    # çalışır çalışmaz zamanlayıcı durdurulur ve aynı iş iki kez yapılmaz.
    def self.later(delay = 0.1, &blk)
      fired = false
      id = nil
      id = UI.start_timer(delay, false) do
        UI.stop_timer(id) if id
        next if fired
        fired = true
        blk.call
      end
      id
    end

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

    def self.dialog_html(s)
      rows = OPTIONS.map do |key, label|
        chk = s[key] ? ' checked' : ''
        %(<label class="row"><span>#{h(label)}</span><input type="checkbox" id="#{key}"#{chk}></label>)
      end.join("\n")
      <<-HTML
<!DOCTYPE html>
<html><head><meta charset="utf-8">
<style>
  * { box-sizing: border-box; }
  body { margin: 0; padding: 18px 22px 12px; font: 13px -apple-system, "Segoe UI", sans-serif;
         background: #ececec; color: #222; display: flex; flex-direction: column; min-height: 100vh; }
  .row { display: flex; align-items: center; justify-content: space-between; padding: 7px 0; cursor: pointer; }
  input[type=text] { width: 130px; padding: 4px 6px; font-size: 13px; border: 1px solid #aaa; border-radius: 4px; }
  input[type=checkbox] { width: 16px; height: 16px; }
  .hint { font-size: 11px; color: #666; margin: -2px 0 6px; }
  hr { border: none; border-top: 1px solid #d0d0d0; margin: 8px 0; }
  .btns { display: flex; justify-content: flex-end; gap: 10px; margin-top: 16px; }
  button { padding: 6px 18px; font-size: 13px; border-radius: 6px; border: 1px solid #aaa; background: #fff; cursor: pointer; }
  button.ok { background: #2f7cf6; color: #fff; border-color: #2f7cf6; }
  .err { color: #c0392b; font-size: 12px; min-height: 14px; }
  .footer { margin-top: auto; padding-top: 14px; text-align: center; font-size: 11px; color: #888; }
</style></head>
<body>
  <label class="row"><span>Boşluk toleransı</span><input type="text" id="tol" value="#{h(s[:tol].to_l.to_s)}"></label>
  <div class="hint">Gerçek ölçekli haritalarda 0,1–0,5 m deneyin.</div>
  <div class="err" id="err"></div>
  <hr>
  #{rows}
  <div class="btns">
    <button onclick="sketchup.cancel()">Vazgeç</button>
    <button class="ok" onclick="ok()">Tamam</button>
  </div>
  <div class="footer">Created by GD</div>
<script>
  var sent = false;
  function ok() {
    if (sent) return;
    var d = { tol: document.getElementById('tol').value };
    #{OPTIONS.map { |k, _| "d['#{k}'] = document.getElementById('#{k}').checked;" }.join(' ')}
    sent = true;
    sketchup.ok(JSON.stringify(d));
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

    def self.show_dialog(scope)
      @dlg.close if @dlg && @dlg.visible?
      dlg = UI::HtmlDialog.new(
        dialog_title: 'GD Tools — Yüzey Oluştur',
        preferences_key: 'GK_YuzeyOlustur_Dialog',
        scrollable: false, resizable: false,
        width: 360, height: 440,
        style: UI::HtmlDialog::STYLE_DIALOG
      )
      dlg.set_html(dialog_html(settings))
      dlg.add_action_callback('cancel') { |_ctx| dlg.close }
      dlg.add_action_callback('ok') do |_ctx, json|
        data = JSON.parse(json.to_s)
        tol = parse_length(data['tol'])
        if tol.nil? || tol <= 0
          dlg.execute_script("showError('Tolerans okunamadı. Örnek: 0,5 m veya 5 mm')")
        else
          opts = { tol: tol }
          OPTIONS.each { |k, _| opts[k] = data[k.to_s] ? true : false }
          opts.each { |k, v| Sketchup.write_default(PREF, k == :flat ? 'plane' : k.to_s, v) }
          dlg.close
          GD::Tools.later { run(scope, opts) }
        end
      end
      dlg.center
      dlg.show
      @dlg = dlg
    end

    # Boşta ucu kalan çizgileri seçer (sızıntı / açık nokta bulmak için)
    def self.select_open_ends
      model = Sketchup.active_model
      ents = model.active_entities
      src = model.selection.empty? ? ents.to_a : model.selection.to_a
      open = src.grep(Sketchup::Edge).select do |e|
        e.valid? && e.vertices.any? { |v| v.edges.length == 1 }
      end
      model.selection.clear
      model.selection.add(open)
      if open.empty?
        UI.messagebox('Açık uç bulunamadı. Çizgiler kapalı görünüyor.')
      else
        UI.messagebox("#{open.length} çizginin bir ucu boşta, bunlar seçildi (mavi görünür).\n\n" \
                      "Yüzeyi oluşmayan bölgenin çevresindeki seçili uçları kapatın " \
                      "(bir çizgiyle birleştirin) ve eklentiyi tekrar çalıştırın.")
      end
    end

    # ------------------------------------------------------------------
    # Basit 3B ızgara (yakın çizgi / nokta aramayı hızlandırmak için)
    # ------------------------------------------------------------------
    class Grid
      def initialize(cell)
        @c = cell.to_f
        @h = {}
      end

      def key(p)
        [(p.x.to_f / @c).floor, (p.y.to_f / @c).floor, (p.z.to_f / @c).floor]
      end

      def add(k, obj)
        (@h[k] ||= []) << obj
      end

      def near(k)
        out = []
        x, y, z = k
        (-1..1).each do |i|
          (-1..1).each do |j|
            (-1..1).each do |l|
              a = @h[[x + i, y + j, z + l]]
              out.concat(a) if a
            end
          end
        end
        out.uniq
      end

      # Doğru parçası boyunca örnekleyerek geçtiği hücreleri döndürür
      def segment_keys(a, b)
        len = a.distance(b).to_f
        n = [(len / (@c * 0.5)).ceil, 1].max
        keys = {}
        (0..n).each do |i|
          t = i.to_f / n
          p = Geom::Point3d.new(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, a.z + (b.z - a.z) * t)
          keys[key(p)] = true
        end
        keys.keys
      end
    end

    def self.cell_size(edges, tol)
      bb = Geom::BoundingBox.new
      edges.each { |e| bb.add(e.start.position, e.end.position) }
      diag = bb.empty? ? 0.0 : bb.diagonal.to_f
      [diag / 300.0, tol * 2.0, EPS * 100].max
    end

    # ------------------------------------------------------------------
    # Yardımcılar
    # ------------------------------------------------------------------
    def self.gather(items, map, visited)
      items.each do |e|
        case e
        when Sketchup::Edge
          (map[e.parent.entities] ||= []) << e
        when Sketchup::Group, Sketchup::ComponentInstance
          d = e.definition
          next if visited[d]
          visited[d] = true
          gather(d.entities.to_a, map, visited)
        end
      end
      map
    end

    def self.live(edges)
      edges.select { |e| e.valid? && e.length.to_f > EPS }.uniq
    end

    # Noktanın çizginin İÇİNDE (uçlarda değil) olup olmadığını ve parametresini verir
    def self.interior_param(e, pt)
      a = e.start.position
      b = e.end.position
      v = b - a
      len = v.length.to_f
      return nil if len < EPS
      t = (pt - a).dot(v) / (len * len)
      return nil if t * len < EPS || (1 - t) * len < EPS
      foot = Geom::Point3d.new(a.x + v.x * t, a.y + v.y * t, a.z + v.z * t)
      return nil if foot.distance(pt).to_f > EPS * 10
      t
    end

    # Bir çizgiyi verilen noktalardan böler, tüm parçaları döndürür
    def self.split_edge(edge, points)
      pieces = [edge]
      points.each do |pt|
        piece = nil
        t = nil
        pieces.each do |e|
          next unless e.valid?
          t = interior_param(e, pt)
          if t
            piece = e
            break
          end
        end
        next unless piece
        ne = piece.split(t)
        pieces << ne if ne
      end
      pieces
    end

    # ------------------------------------------------------------------
    # 1) Düzlem bulma ve tek düzleme oturtma
    #    AutoCAD çizimleri yatay, dikey ya da eğik gelebilir; çizimin
    #    gerçek düzlemi bulunur ve sapan noktalar o düzleme taşınır.
    # ------------------------------------------------------------------
    def self.fit_plane(points)
      return nil if points.length < 3
      step = [points.length / 4000, 1].max
      sample = []
      points.each_with_index { |p, i| sample << p if i % step == 0 }
      pl = (Geom.fit_plane_to_points(sample) rescue nil)
      return nil unless pl
      n = Geom::Vector3d.new(pl[0], pl[1], pl[2])
      return nil unless n.valid?
      n.normalize!
      # Okunabilir yön: yatay çizimde yukarı, dikeyde izleyiciye (-Y) / +X
      if n.z.abs > 0.1
        n.reverse! if n.z < 0
      elsif n.y.abs > n.x.abs
        n.reverse! if n.y > 0
      else
        n.reverse! if n.x < 0
      end
      n = Geom::Vector3d.new(0, 0, 1) if n.z > 0.9995
      d = points.map { |p| n.x * p.x.to_f + n.y * p.y.to_f + n.z * p.z.to_f }.sort
      dm = d[d.length / 2]
      origin = Geom::Point3d.new(n.x * dm, n.y * dm, n.z * dm)
      [origin, n]
    end

    def self.plane_info(edges)
      pts = live(edges).flat_map(&:vertices).uniq.map(&:position)
      pl = fit_plane(pts)
      return nil unless pl
      o, n = pl
      dev = pts.map { |p| p.distance_to_plane([o, n]).to_f }.max || 0.0
      [o, n, dev]
    end

    def self.horizontal?(n)
      n.z.abs > 0.999
    end

    def self.flatten(entities, edges)
      verts = live(edges).flat_map(&:vertices).uniq
      pl = fit_plane(verts.map(&:position))
      return 0 unless pl
      o, n = pl
      moved = []
      vecs  = []
      verts.each do |v|
        p = v.position
        dist = (p - o).dot(n)
        next if dist.abs < 1e-6
        moved << v
        vecs << Geom::Vector3d.new(-n.x * dist, -n.y * dist, -n.z * dist)
      end
      entities.transform_by_vectors(moved, vecs) unless moved.empty?
      moved.length
    end

    # Bina modu: birbirine bağlı her çizgi grubu (bir bina sınırı) kendi
    # yüksekliğinde kalır. Şeklin köşeleri farklı Z'lerdeyse en alttaki
    # Z'ye hizalanır ki SketchUp yüzey koyabilsin. Şekiller birbirine göre
    # taşınmaz; zaten yüzeyi olan (3B) geometriye dokunulmaz.
    def self.level_shapes(entities, edges)
      seen = {}
      shapes = 0
      leveled = 0
      verts_all = []
      vecs_all  = []
      live(edges).each do |e|
        next if seen[e]
        conn = e.all_connected
        comp = conn.grep(Sketchup::Edge)
        comp.each { |x| seen[x] = true }
        shapes += 1
        next if conn.any? { |x| x.is_a?(Sketchup::Face) }
        verts = comp.flat_map(&:vertices).uniq
        zs = verts.map { |v| v.position.z.to_f }
        zmin = zs.min
        next if zs.max - zmin < 1e-6
        verts.each do |v|
          dz = zmin - v.position.z.to_f
          next if dz.abs < 1e-9
          verts_all << v
          vecs_all << Geom::Vector3d.new(0, 0, dz)
        end
        leveled += 1
      end
      entities.transform_by_vectors(verts_all, vecs_all) unless verts_all.empty?
      [shapes, leveled]
    end

    # Dikey / eğik çizimi kendi merkezinde döndürerek yatay hale getirir
    def self.lay_flat(entities, edges)
      list = live(edges)
      pl = plane_info(list)
      return false unless pl
      _o, n, _dev = pl
      return false if horizontal?(n)
      z = Geom::Vector3d.new(0, 0, 1)
      axis = n * z
      return false unless axis.valid?
      bb = Geom::BoundingBox.new
      list.each { |e| bb.add(e.start.position, e.end.position) }
      rot = Geom::Transformation.rotation(bb.center, axis, n.angle_between(z))
      entities.transform_entities(rot, list)
      true
    end

    # ------------------------------------------------------------------
    # 2) Kesişen çizgileri kesişim noktalarından böl
    # ------------------------------------------------------------------
    def self.seg_intersect(e, f, tol)
      a0 = e.start.position; a1 = e.end.position
      b0 = f.start.position; b1 = f.end.position
      u = a1 - a0
      v = b1 - b0
      return nil if u.parallel?(v)
      pa, pb = Geom.closest_points([a0, a1], [b0, b1])
      return nil unless pa && pb
      return nil if pa.distance(pb).to_f > tol
      lu = u.length.to_f
      lv = v.length.to_f
      s = (pa - a0).dot(u) / (lu * lu)
      t = (pb - b0).dot(v) / (lv * lv)
      return nil if s * lu < -EPS || (1 - s) * lu < -EPS
      return nil if t * lv < -EPS || (1 - t) * lv < -EPS
      ia = s * lu > EPS && (1 - s) * lu > EPS
      ib = t * lv > EPS && (1 - t) * lv > EPS
      return nil unless ia || ib
      [pa, pb, ia, ib]
    end

    def self.split_intersections(ents, edges, tol, cell)
      list = live(edges)
      grid = Grid.new(cell)
      cells = list.each_with_index.map do |e, i|
        ks = grid.segment_keys(e.start.position, e.end.position)
        ks.each { |k| grid.add(k, i) }
        ks
      end

      splits  = {}
      bridges = []
      list.each_with_index do |e, i|
        cand = {}
        cells[i].each { |k| grid.near(k).each { |j| cand[j] = true if j > i } }
        ev = e.vertices
        cand.each_key do |j|
          f = list[j]
          next unless (ev & f.vertices).empty?
          r = seg_intersect(e, f, tol)
          next unless r
          pa, pb, ia, ib = r
          (splits[e] ||= []) << pa if ia
          (splits[f] ||= []) << pb if ib
          bridges << [pa, pb] if pa.distance(pb).to_f > EPS
        end
        Sketchup.status_text = "Kesişimler aranıyor: #{i}/#{list.length}" if i % 500 == 0
      end

      new_edges = []
      count = 0
      splits.each do |edge, pts|
        next unless edge.valid?
        pieces = split_edge(edge, pts)
        count += pieces.length - 1
        new_edges.concat(pieces)
      end
      bridges.each do |pa, pb|
        l = (ents.add_line(pa, pb) rescue nil)
        new_edges << l if l
      end
      [new_edges, count]
    end

    # ------------------------------------------------------------------
    # 3) Küçük boşlukları kapat
    # ------------------------------------------------------------------
    # free_from: verilirse yalnızca bu çizgilerin boşta uçları onarılır.
    # Blok verilirse bağlantı çizgileri bloğa (a, b) olarak bırakılır;
    # blok eklenen çizgilerin dizisini döndürmelidir.
    def self.close_gaps(ents, edges, tol, cell, free_from = nil, &adder)
      list  = live(edges)
      verts = list.flat_map(&:vertices).uniq
      vgrid = Grid.new(cell)
      verts.each { |v| vgrid.add(vgrid.key(v.position), v) }
      egrid = Grid.new(cell)
      list.each { |e| egrid.segment_keys(e.start.position, e.end.position).each { |k| egrid.add(k, e) } }

      src  = free_from ? live(free_from).flat_map(&:vertices).uniq : verts
      free = src.select { |v| v.edges.length == 1 }
      line_ops  = []
      edge_cuts = {}
      paired    = {}

      free.each do |v|
        p     = v.position
        own   = v.edges.first
        other = own.other_vertex(v)
        dir   = p - other.position
        next if dir.length.to_f < EPS
        dir.normalize!
        k = vgrid.key(p)

        # a) En yakın uç noktaya bağla (geriye doğru dönmeyenler)
        best = nil
        bd = tol
        vgrid.near(k).each do |w|
          next if w == v || w == other
          d = p.distance(w.position).to_f
          next if d < EPS || d > bd
          next if (w.position - p).dot(dir) < -0.17 * d
          best = w
          bd = d
        end
        if best
          pair = [v.entityID, best.entityID].sort
          next if paired[pair]
          paired[pair] = true
          line_ops << [p, best.position]
          next
        end

        # b) Yakındaki bir çizgiye uzat (önce doğrultu boyunca, yoksa dik)
        hit = nil
        hit_d = tol
        hit_ext = false
        egrid.near(k).each do |f|
          next if !f.valid? || f == own || f.vertices.include?(v)
          a = f.start.position
          b = f.end.position
          fv = b - a
          lf = fv.length.to_f
          next if lf < EPS

          unless dir.parallel?(fv)
            q1, q2 = Geom.closest_points([p, dir], [a, b])
            if q1 && q2 && q1.distance(q2).to_f < EPS * 10
              s = (q2 - p).dot(dir)
              t = (q2 - a).dot(fv) / (lf * lf)
              d = p.distance(q2).to_f
              if s > EPS && d <= tol && t * lf >= -EPS && (1 - t) * lf >= -EPS
                if !hit_ext || d < hit_d
                  hit = [f, q2]
                  hit_d = d
                  hit_ext = true
                end
              end
            end
          end
          next if hit_ext

          foot = p.project_to_line([a, b])
          t = (foot - a).dot(fv) / (lf * lf)
          next if t * lf < -EPS || (1 - t) * lf < -EPS
          d = p.distance(foot).to_f
          next if d < EPS || d > hit_d
          next if (foot - p).dot(dir) < -0.17 * d
          hit = [f, foot]
          hit_d = d
        end
        next unless hit
        f, q = hit
        (edge_cuts[f] ||= []) << q
        line_ops << [p, q]
      end

      new_edges = []
      edge_cuts.each do |f, pts|
        next unless f.valid?
        new_edges.concat(split_edge(f, pts))
      end
      bridged = 0
      line_ops.each do |a, b|
        if adder
          ls = Array(adder.call(a, b)).compact
          next if ls.empty?
          new_edges.concat(ls)
        else
          l = (ents.add_line(a, b) rescue nil)
          next unless l
          new_edges << l
        end
        bridged += 1
      end
      [new_edges, bridged]
    end

    # ------------------------------------------------------------------
    # 4) Kesişim noktasını aşan kısa taşmaları sil
    # ------------------------------------------------------------------
    def self.remove_stubs(ents, edges, tol)
      stubs = live(edges).select do |e|
        e.length.to_f <= tol && e.faces.empty? &&
          e.vertices.count { |v| v.edges.length == 1 } == 1
      end
      ents.erase_entities(stubs) unless stubs.empty?
      stubs.length
    end

    # ------------------------------------------------------------------
    # 5) Yüzey oluştur
    # ------------------------------------------------------------------
    def self.make_faces(edges)
      count = 0
      old = {}
      live(edges).each { |e| e.faces.each { |f| old[f] = true } }
      edges.each_with_index do |edge, i|
        next unless edge.valid?
        next if edge.faces.length >= 2
        count += edge.find_faces.to_i
        Sketchup.status_text = "Yüzey oluşturuluyor: #{i}/#{edges.length}" if i % 500 == 0
      end
      face_up(edges, old)
      count
    end

    # Yeni oluşan yüzler yukarı (ön yüzü görünecek şekilde) baksın. SketchUp
    # yerdeki çizimlerde yüzü aşağı bakar oluşturur. Önceden var olan yüzlere
    # ve tam dik yüzlere dokunulmaz.
    def self.face_up(edges, old = {})
      n = 0
      live(edges).flat_map(&:faces).uniq.each do |f|
        next if old[f]
        next unless f.valid? && f.normal.z < -1e-6
        f.reverse!
        n += 1
      end
      n
    end

    # ------------------------------------------------------------------
    # 6) Delikli yüzeyler: çizimi, altına konan büyük bir yüzeyin üzerine
    #    yeniden çizer. Böylece SketchUp kapalı her döngüde yüzeyi böler;
    #    adalar ayrı yüzey, yollar ise içinde delikler olan yüzey olur.
    #    En sonda dış çerçeve ve dışarıda kalan alan silinir.
    #    Yalnızca yatay düzlemdeki çizimlerde çalışır.
    # ------------------------------------------------------------------
    def self.fill_with_holes(ents, edges)
      list = live(edges)
      return [0, []] if list.empty?
      pl = plane_info(list)
      return nil unless pl
      o, n, dev = pl
      return nil if dev > EPS * 10

      ax = n.axes
      u = ax[0]
      v = ax[1]
      segs = list.map { |e| [e.start.position, e.end.position, e.layer] }
      us = []
      vs = []
      segs.each do |a, b, _|
        [a, b].each do |p|
          w = p - o
          us << w.dot(u)
          vs << w.dot(v)
        end
      end
      u0, u1 = us.minmax
      v0, v1 = vs.minmax
      m = [Math.hypot(u1 - u0, v1 - v0) * 0.05, 1.m.to_f].max
      u0 -= m; u1 += m; v0 -= m; v1 += m
      corner = lambda do |a, b|
        Geom::Point3d.new(o.x + u.x * a + v.x * b, o.y + u.y * a + v.y * b, o.z + u.z * a + v.z * b)
      end

      ents.erase_entities(list)
      face = ents.add_face(corner.call(u0, v0), corner.call(u1, v0), corner.call(u1, v1), corner.call(u0, v1))
      frame = face.edges

      new_edges = []
      segs.each_with_index do |(a, b, layer), i|
        l = (ents.add_line(a, b) rescue nil)
        if l
          (l.layer = layer) rescue nil
          new_edges << l
        end
        Sketchup.status_text = "Delikli yüzeyler: #{i}/#{segs.length} çizgi" if i % 300 == 0
      end

      ents.erase_entities(frame.select(&:valid?))
      new_edges = live(new_edges)
      make_faces(new_edges) # bölünmeden kalan döngü varsa
      faces = new_edges.flat_map(&:faces).uniq
      faces.each { |f| f.reverse! if f.normal.dot(n) < 0 }
      face_up(new_edges)
      [faces.length, new_edges]
    end

    # ------------------------------------------------------------------
    # Ana işlem
    # ------------------------------------------------------------------
    def self.run(scope, opts = nil)
      opts ||= settings
      model = Sketchup.active_model
      items =
        if scope == :selection
          sel = model.selection.to_a
          if sel.empty?
            r = UI.messagebox('Seçim boş. Tüm aktif çizim üzerinde çalıştırılsın mı?', MB_YESNO)
            return unless r == IDYES
            model.active_entities.to_a
          else
            sel
          end
        else
          model.active_entities.to_a
        end

      map = gather(items, {}, {})
      total = map.values.inject(0) { |a, l| a + l.length }
      if total.zero?
        UI.messagebox('İşlenecek çizgi bulunamadı.')
        return
      end

      tol = opts[:tol]
      st = Hash.new(0)

      # Dikey / eğik gelen çizim: yatay yapmayı teklif et
      lay = false
      if opts[:bld]
        opts = opts.merge(flat: false, holes: false)
      end
      tilted = false
      unless opts[:bld]
        tilted = map.any? do |_ents, edges|
          pl = plane_info(edges)
          pl && !horizontal?(pl[1])
        end
      end
      if tilted
        r = UI.messagebox("Çizim yatay değil, dikey ya da eğik duruyor.\n\n" \
                          "Yatay hale getirilsin mi? (Araziye giydirmek için yatay olması gerekir.)\n\n" \
                          "Evet: döndürüp yatay yapar\nHayır: olduğu düzlemde yüzey oluşturur\n\n" \
                          "Binalar farklı yüksekliklerde duruyorsa İptal'e basıp 'Bina modu'nu açın.", MB_YESNOCANCEL)
        return if r == IDCANCEL
        lay = (r == IDYES)
      end
      if map.length > 20 && opts[:holes] && !opts[:bld]
        st[:groups] = map.length
      end

      t0 = Time.now
      model.start_operation('Yüzey Oluştur', true)
      begin
        map.each do |ents, edges|
          if opts[:bld]
            sh, lv = level_shapes(ents, edges)
            st[:shapes] += sh
            st[:leveled] += lv
            edges = live(edges)
          end
          if lay && lay_flat(ents, edges)
            st[:laid] += 1
            edges = live(edges)
          end
          if opts[:flat]
            st[:flat] += flatten(ents, edges)
            edges = live(edges)
          end
          cell = cell_size(live(edges), tol)

          if opts[:split]
            ne, n = split_intersections(ents, edges, tol, cell)
            edges = live(edges + ne)
            st[:split] += n
          end
          if opts[:gaps]
            ne, n = close_gaps(ents, edges, tol, cell)
            edges = live(edges + ne)
            st[:gaps] += n
          end
          if opts[:stubs]
            st[:stubs] += remove_stubs(ents, edges, tol)
            edges = live(edges)
          end
          if opts[:holes]
            r = fill_with_holes(ents, edges)
            if r
              st[:faces] += r[0]
              st[:open] += r[1].count { |e| e.valid? && e.vertices.any? { |v| v.edges.length == 1 } }
              next
            end
            st[:nonplanar] += 1
          end
          st[:faces] += make_faces(edges)
        end
        model.commit_operation
      rescue => err
        model.abort_operation
        Sketchup.status_text = ''
        UI.messagebox("Hata oluştu, işlem geri alındı:\n#{err.message}")
        return
      end

      Sketchup.status_text = ''
      msg  = "#{st[:faces]} yüzey oluşturuldu.\n"
      msg += "#{total} çizgi tarandı (#{(Time.now - t0).round(1)} sn).\n"
      msg += "Tolerans: #{tol.to_l}\n\n"
      msg += "• Çizim yatay hale getirildi\n" if st[:laid] > 0
      if opts[:bld]
        msg += "• Bina modu: #{st[:shapes]} şekil kendi yüksekliğinde bırakıldı\n"
        msg += "• #{st[:leveled]} şeklin köşeleri en alttaki Z'ye hizalandı (yüzey oluşabilmesi için)\n" if st[:leveled] > 0
      end
      msg += "• #{st[:flat]} köşe çizimin düzlemine oturtuldu\n" if opts[:flat]
      msg += "• #{st[:split]} kesişim noktasından bölündü\n" if opts[:split]
      msg += "• #{st[:gaps]} boşluk kapatıldı\n" if opts[:gaps]
      msg += "• #{st[:stubs]} kısa taşma silindi\n" if opts[:stubs]
      if st[:open] > 0
        msg += "\n#{st[:open]} çizginin ucu hâlâ boşta. Yüzeyi oluşmayan bir bölge (ör. yollar) " \
               "dışarıya açılıyorsa dış alanla birlikte silinir. Yerlerini görmek için " \
               "'Açık uçları seç' komutunu kullanın ya da toleransı artırın.\n"
      end
      if st[:groups] > 0
        msg += "\nÇizgiler #{st[:groups]} ayrı grup/bileşen içinde. Yollar gibi gruplar arasında kalan alanlara " \
               "yüzey oluşması için önce çizimi tamamen patlatın (Explode) ve tekrar çalıştırın.\n"
      end
      if st[:nonplanar] > 0
        msg += "\nÇizim tek bir düzlemde olmadığı için delikli yüzey modu atlandı. " \
               "'Tek düzleme oturt' seçeneğini açıp tekrar deneyin."
      end
      existing = map.values.flatten.count { |e| e.valid? && !e.faces.empty? }
      if st[:faces].zero? && existing > 0
        msg += "\nSeçili şekillerin yüzeyleri zaten var, yeni yüzey gerekmedi."
      elsif st[:faces].zero?
        msg += "\nHiç yüzey oluşmadıysa toleransı biraz artırmayı ya da 'Tek düzleme oturt' seçeneğini açmayı deneyin."
      end
      UI.messagebox(msg)
    end

    def self.run_with_dialog(scope)
      show_dialog(scope)
    end

    # Araç listesi. Yöntem olduğu için güncellemede yeniden tanımlanır;
    # sağ tık menüsü her açılışta buradan kurulduğundan yeni araçlar
    # yeniden başlatmadan orada görünür.
    def self.add_tools(m)
      y = m.add_submenu('Yüzey Oluştur')
      y.add_item('Seçimden yüzey oluştur (ayarlarla)...') { run_with_dialog(:selection) }
      y.add_item('Tüm çizimden yüzey oluştur (ayarlarla)...') { run_with_dialog(:all) }
      y.add_item('Hızlı: seçimden yüzey oluştur (son ayarlar)') { run(:selection) }
      y.add_separator
      y.add_item('Açık uçları seç (sızıntı bul)') { select_open_ends }
      m.add_item('Temizle (Cleanup)...') { Cleanup.start }
      m.add_item('Fillet / Chamfer...') { Fillet.start }
      m.add_item('Shell (et kalınlığı)...') { Shell.start }
      m.add_item('Thicken (yüzeyi kalınlaştır)...') { Thicken.start }
      m.add_item('Böl (Split body)') { Split.start }
      m.add_item('Revolve (döndürerek katı)...') { Revolve.start }
      m.add_item('Sweep (yol boyunca katı)...') { Sweep.start }
      m.add_item('Loft (profiller arası geçiş)...') { Loft.start }
      m.add_item('Offset face (yüzü ötele)...') { OffsetFace.start }
      m.add_item('Mirror (ayna)...') { Mirror.start }
      m.add_item('Pattern (çoğalt)...') { Pattern.start }
      m.add_item('Stretch by Area (alanla uzat)') { Stretch.start }
      pr = m.add_submenu('3D baskı')
      pr.add_item('3MF olarak dışa aktar...') { Print3D.export }
      pr.add_item('Baskıya hazırlık kontrolü') { Print3D.check }
      b = m.add_submenu('Boolean (katı olması gerekmez)')
      b.add_item('Çıkar (Subtract)...') { Bool.start(:subtract) }
      b.add_item('Birleştir (Union)') { Bool.start(:union) }
      b.add_item('Kesişim (Intersect)') { Bool.start(:intersect) }
      m.add_separator
      m.add_item('Araziye giydir (Drape)...') { Drape.start }
      m.add_item('Kat sayısına göre yükselt (DXF)...') { Kat.start }
      m.add_item('Binaları araziye indir') { Indir.run(:min) }
    end

    # Menü kaydı: SketchUp menüden öğe silmeye izin vermez, üst menü de
    # yalnızca açılışta kurulur. Eklenen öğeler kaydedilir; güncellemeden
    # sonra add_tools yeniden çalıştırılıp yalnızca yeni öğeler eklenir.
    class MenuSync
      def initialize(menu, seen, first)
        @m = menu
        @seen = seen
        @first = first
      end

      def add_item(label, &blk)
        return if @seen.key?(label)
        @seen[label] = true
        @m.add_item(label, &blk)
      end

      def add_submenu(label)
        h = @seen[label]
        unless h.is_a?(Hash)
          h = { menu: @m.add_submenu(label), seen: {} }
          @seen[label] = h
        end
        MenuSync.new(h[:menu], h[:seen], @first)
      end

      def add_separator
        @m.add_separator if @first
      end
    end

    def self.sync_menu
      return unless @top_menu
      add_tools(MenuSync.new(@top_menu, @menu_seen, false))
    end

    unless file_loaded?(__FILE__)
      # Her araç ayrı bir seçenek: Extensions > GD Tools
      top = UI.menu('Extensions').add_submenu('GD Tools')
      @top_menu = top
      @menu_seen = {}
      add_tools(MenuSync.new(top, @menu_seen, true))
      top.add_separator
      mcp = top.add_submenu('MCP sunucusu (Claude)')
      i_start = mcp.add_item('Başlat') { MCP.start(true) }
      mcp.set_validation_proc(i_start) { MCP.running? ? MF_GRAYED : MF_ENABLED }
      i_stop = mcp.add_item('Durdur') { MCP.stop }
      mcp.set_validation_proc(i_stop) { MCP.running? ? MF_ENABLED : MF_GRAYED }
      i_auto = mcp.add_item('Açılışta otomatik başlat') { MCP.toggle_auto }
      mcp.set_validation_proc(i_auto) { MCP.auto? ? MF_CHECKED : MF_UNCHECKED }
      top.add_separator
      top.add_item('Güncellemeleri kontrol et') { Updater.check(true) }
      auto_item = top.add_item('Açılışta otomatik güncelle') { Updater.toggle_auto }
      top.set_validation_proc(auto_item) { Updater.auto? ? MF_CHECKED : MF_UNCHECKED }
      top.add_item("Sürüm #{GD::Tools::VERSION}") { UI.openURL("https://github.com/#{Updater::REPO}") }

      # Sağ tık menüsü: her zaman (seçim boşken de; ör. Stretch by Area)
      UI.add_context_menu_handler do |cm|
        GD::Tools.add_tools(cm.add_submenu('GD Tools'))
      end
      @ctx_always = true

      file_loaded(__FILE__)
    else
      # Güncellemeyle yeniden yüklendi: yeni araçları üst menüye ekle
      sync_menu
      # Eski sürümün sağ tık menüsü yalnızca seçim varken açılıyordu; seçim
      # boşken de görünsün diye bir kez ek işleyici kaydet
      unless @ctx_always
        UI.add_context_menu_handler do |cm|
          GD::Tools.add_tools(cm.add_submenu('GD Tools')) if Sketchup.active_model.selection.empty?
        end
        @ctx_always = true
      end
    end

  end
end

require File.join(File.dirname(__FILE__), 'geo.rb')
require File.join(File.dirname(__FILE__), 'drape.rb')
require File.join(File.dirname(__FILE__), 'kat_core.rb')
require File.join(File.dirname(__FILE__), 'kat.rb')
require File.join(File.dirname(__FILE__), 'indir.rb')
require File.join(File.dirname(__FILE__), 'cleanup.rb')
require File.join(File.dirname(__FILE__), 'fillet_math.rb')
require File.join(File.dirname(__FILE__), 'fillet.rb')
require File.join(File.dirname(__FILE__), 'bool_core.rb')
require File.join(File.dirname(__FILE__), 'bool.rb')
require File.join(File.dirname(__FILE__), 'shell_core.rb')
require File.join(File.dirname(__FILE__), 'shell.rb')
require File.join(File.dirname(__FILE__), 'thicken.rb')
require File.join(File.dirname(__FILE__), 'split.rb')
require File.join(File.dirname(__FILE__), 'sweep.rb')
require File.join(File.dirname(__FILE__), 'revolve.rb')
require File.join(File.dirname(__FILE__), 'loft_core.rb')
require File.join(File.dirname(__FILE__), 'loft.rb')
require File.join(File.dirname(__FILE__), 'xform_core.rb')
require File.join(File.dirname(__FILE__), 'xform.rb')
require File.join(File.dirname(__FILE__), 'mirror.rb')
require File.join(File.dirname(__FILE__), 'pattern.rb')
require File.join(File.dirname(__FILE__), 'offset_face.rb')
require File.join(File.dirname(__FILE__), 'mesh_core.rb')
require File.join(File.dirname(__FILE__), 'print3d.rb')
require File.join(File.dirname(__FILE__), 'stretch.rb')
require File.join(File.dirname(__FILE__), 'updater.rb')
require File.join(File.dirname(__FILE__), 'mcp.rb')

unless file_loaded?('gd_tools_autoupdate')
  # Açılıştan birkaç saniye sonra GitHub'da yeni sürüm var mı bak
  GD::Tools.later(5) { GD::Tools::Updater.check(false) if GD::Tools::Updater.auto? }
  # SketchUp açık kaldıkça 15 dakikada bir yeni sürüm var mı bak
  UI.start_timer(15 * 60, true) { GD::Tools::Updater.check(false) if GD::Tools::Updater.auto? }
  # MCP sunucusu isteğe bağlı olarak açılışta başlar
  GD::Tools.later(2) { GD::Tools::MCP.start(false) if GD::Tools::MCP.auto? }
  file_loaded('gd_tools_autoupdate')
end
