# encoding: UTF-8
require 'sketchup.rb'
require 'json'

module GD
  module Tools
    # Mirror: seçimi bir düzleme göre aynalar (Shapr3D "Mirror").
    #  - Düzlem: kırmızı / yeşil / mavi eksene dik (seçimin ortasından ya da
    #    bir kenarından) veya seçimde ayrıca duran düz bir yüz / düz grup.
    #  - Kopya (varsayılan) ya da taşı.
    #  - Birleştir: tek nesnede ayna kopyası orijinalle tek katıya birleşir
    #    (yarım modeli tamamlamak için). Gruplanmamış geometri zaten birleşir.
    module Mirror
      X = GD::Tools::Xform
      XC = GD::Tools::XformCore
      PREF = 'GD_Tools_Mirror'.freeze
      AXES = { 'x' => [1.0, 0.0, 0.0], 'y' => [0.0, 1.0, 0.0], 'z' => [0.0, 0.0, 1.0] }.freeze

      def self.settings
        {
          axis: Sketchup.read_default(PREF, 'axis', 'x').to_s,
          pos: Sketchup.read_default(PREF, 'pos', 'max').to_s,
          copy: Sketchup.read_default(PREF, 'copy', true) ? true : false,
          merge: Sketchup.read_default(PREF, 'merge', false) ? true : false
        }
      end

      def self.parse(sel)
        return 'Hiçbir şey seçili değil.' if sel.empty?
        s = X.split_selection(sel, true)
        return 'Aynalanacak nesne yok (yalnızca düzlem ya da eksen seçilmiş).' if s[:objs].empty? && s[:loose].empty?
        s
      end

      def self.plane_for(s, opts)
        return opts[:plane] if opts[:plane]
        if opts[:axis] == 'sel' && s[:plane]
          return [X.a(s[:plane][0]), X.a(s[:plane][1])]
        end
        n = AXES[opts[:axis]] || AXES['x']
        b = X.bounds(s[:objs] + s[:loose])
        k = AXES.values.index(n)
        lo = X.a(b.min)[k]
        hi = X.a(b.max)[k]
        v = { 'min' => lo, 'max' => hi }[opts[:pos]] || (lo + hi) / 2.0
        p = X.a(b.center)
        p[k] = v
        [p, n]
      end

      def self.run(opts)
        model = Sketchup.active_model
        s = parse(model.selection.to_a)
        return alert(s) if s.is_a?(String)
        p, n = plane_for(s, opts)
        arr = XC.reflection(p, n)
        model.start_operation('GD Tools: Mirror', true)
        begin
          ents = model.active_entities
          made = X.place_many(ents, s[:objs], s[:loose], [arr], opts[:copy])
          merged = 0
          if opts[:merge] && opts[:copy]
            # Her nesne kendi ayna kopyasıyla birleşir
            b = GD::Tools::Bool
            s[:objs].each_with_index do |o, i|
              c = made[i]
              next unless o.valid? && c && c.valid?
              res, = b.step(ents, b.flat_copy(ents, o), b.flat_copy(ents, c), :union)
              res.name = o.name
              res.layer = o.layer
              res.material = o.material if o.material
              o.erase!
              c.erase!
              made[i] = res
              merged += 1
            end
          end
          model.commit_operation
          model.selection.clear
          live = made.select { |e| e.respond_to?(:valid?) && e.valid? && (X.inst?(e) || e.is_a?(Sketchup::Face) || e.is_a?(Sketchup::Edge)) }
          model.selection.add(live) unless live.empty?
          what = if opts[:plane] then 'tıklanan yüze'
                 elsif opts[:axis] == 'sel' then 'seçili düzleme'
                 else "#{opts[:axis].upcase} eksenine dik düzleme"
                 end
          msg  = "Mirror tamamlandı: #{what} göre #{opts[:copy] ? 'ayna kopyası oluşturuldu' : 'aynalandı'}.\n"
          msg += "• #{merged} nesne ayna kopyasıyla birleştirildi\n" if merged > 0
          msg += "\nCtrl+Z ile geri alınır."
          Sketchup.status_text = msg.lines.first.strip
        rescue => e
          model.abort_operation
          UI.messagebox("Mirror başarısız oldu, işlem geri alındı:\n#{e.message}")
        end
      end

      # Tıklanan yüzün dünya koordinatlarında düzlemi (grupların içindeki
      # yüzler dahil): [nokta, normal]
      def self.world_plane(face, tr)
        pts = face.outer_loop.vertices.map { |v| v.position.transform(tr) }
        n = face.normal.transform(tr)
        # Ölçeklenmiş gruplarda normal yönünü üç noktadan düzelt
        a, b, c = pts[0], pts[1], pts[2]
        if a && b && c
          v = (b - a).cross(c - a)
          n = v.dot(n) < 0 ? v.reverse : v if v.valid? && v.length > 1e-9
        end
        n.normalize!
        [X.a(pts[0]), X.a(n)]
      end

      # Ayna düzlemi olacak yüzü modelde tıklatan araç
      class PickTool
        def initialize(opts)
          @opts = opts
          @face = nil
          @tr = nil
        end

        def activate
          Sketchup.status_text = 'Ayna düzlemi olacak yüze tıklayın (grupların içindeki yüzler de olur). Esc: vazgeç'
        end

        def deactivate(view)
          view.invalidate
        end

        def resume(_view)
          activate
        end

        def pick(x, y, view)
          ph = view.pick_helper
          ph.do_pick(x, y)
          @face = nil
          @tr = nil
          ph.count.times do |i|
            path = ph.path_at(i)
            next unless path && path.last.is_a?(Sketchup::Face)
            @face = path.last
            @tr = ph.transformation_at(i)
            break
          end
          view.invalidate
        end

        def onMouseMove(_flags, x, y, view)
          pick(x, y, view)
        end

        def onLButtonDown(_flags, x, y, view)
          pick(x, y, view)
          return UI.beep unless @face
          plane = Mirror.world_plane(@face, @tr)
          Sketchup.active_model.select_tool(nil)
          GD::Tools.later { Mirror.run(@opts.merge(plane: plane)) }
        end

        def onKeyDown(key, _repeat, _flags, _view)
          Sketchup.active_model.select_tool(nil) if key == 27
        end

        def onCancel(_reason, _view)
          Sketchup.active_model.select_tool(nil)
        end

        def draw(view)
          return unless @face && @face.valid?
          pts = @face.outer_loop.vertices.map { |v| v.position.transform(@tr) }
          view.drawing_color = Sketchup::Color.new(255, 120, 0, 90)
          m = @face.mesh(0)
          m.polygons.each do |poly|
            view.draw(GL_POLYGON, poly.map { |i| m.point_at(i.abs).transform(@tr) })
          end
          view.line_width = 3
          view.drawing_color = Sketchup::Color.new(255, 120, 0)
          view.draw(GL_LINE_LOOP, pts)
        end
      end

      def self.alert(why)
        UI.messagebox("#{why}\n\nMirror için aynalanacak grupları / bileşenleri ya da çizimi seçin.\n" \
                      'Belirli bir düzleme göre aynalamak için o düzlemi (düz bir yüz ya da düz bir grup) Shift ile birlikte seçin.')
        nil
      end

      def self.start
        s = parse(Sketchup.active_model.selection.to_a)
        return alert(s) if s.is_a?(String)
        st = settings
        st[:axis] = 'sel' if s[:plane]
        st[:axis] = 'x' if st[:axis] == 'sel' && !s[:plane]
        h = GD::Tools.method(:h)
        n = s[:objs].length
        info = "#{n} nesne#{s[:loose].empty? ? '' : ' + gruplanmamış çizim'} aynalanacak."
        info += ' Seçimdeki düz yüz / grup ayna düzlemi olarak kullanılabilir.' if s[:plane]
        opt = lambda { |id, v, label, cur| "<option value=\"#{v}\"#{cur == v ? ' selected' : ''}>#{label}</option>" }
        axes = ''
        axes += opt.call('axis', 'sel', 'Seçili düzlem', st[:axis]) if s[:plane]
        axes += opt.call('axis', 'pick', 'Yüzey seç (modelde tıkla)', st[:axis])
        axes += opt.call('axis', 'x', 'Kırmızıya (X) dik', st[:axis])
        axes += opt.call('axis', 'y', 'Yeşile (Y) dik', st[:axis])
        axes += opt.call('axis', 'z', 'Maviye (Z) dik', st[:axis])
        pos = opt.call('pos', 'max', 'Seçimin + kenarından', st[:pos]) +
              opt.call('pos', 'min', 'Seçimin − kenarından', st[:pos]) +
              opt.call('pos', 'mid', 'Seçimin ortasından', st[:pos])
        html = <<-HTML
<!DOCTYPE html>
<html><head><meta charset="utf-8">
<style>
  * { box-sizing: border-box; }
  body { margin: 0; padding: 16px 20px 12px; font: 13px -apple-system, "Segoe UI", sans-serif;
         background: #ececec; color: #222; display: flex; flex-direction: column; min-height: 100vh; }
  .info { font-size: 12px; color: #555; margin-bottom: 10px; line-height: 1.4; }
  .row { display: flex; align-items: center; justify-content: space-between; padding: 7px 0; }
  select { font-size: 13px; padding: 3px 4px; border: 1px solid #aaa; border-radius: 4px; background: #fff; width: 190px; }
  .btns { display: flex; justify-content: flex-end; gap: 10px; margin-top: 14px; }
  button { padding: 6px 18px; font-size: 13px; border-radius: 6px; border: 1px solid #aaa; background: #fff; cursor: pointer; }
  button.ok { background: #2f7cf6; color: #fff; border-color: #2f7cf6; }
  .footer { margin-top: auto; padding-top: 12px; text-align: center; font-size: 11px; color: #888; }
</style></head>
<body>
  <div class="info">#{h.call(info)}</div>
  <label class="row"><span>Düzlem</span><select id="axis" onchange="upd()">#{axes}</select></label>
  <div class="info" id="hint">Uygula'ya bastıktan sonra modelde ayna düzlemi olacak yüze tıklayın (grupların içindeki yüzler de olur).</div>
  <label class="row" id="posrow"><span>Konum</span><select id="pos">#{pos}</select></label>
  <label class="row"><span>Kopya oluştur</span><input type="checkbox" id="copy"#{st[:copy] ? ' checked' : ''} onchange="upd()"></label>
  <label class="row" id="mrow"><span>Orijinalle birleştir</span><input type="checkbox" id="merge"#{st[:merge] ? ' checked' : ''}></label>
  <div class="btns">
    <button onclick="sketchup.cancel()">Vazgeç</button>
    <button class="ok" onclick="ok()">Uygula</button>
  </div>
  <div class="footer">Created by GD</div>
<script>
  var sent = false;
  function upd() {
    var ax = document.getElementById('axis').value;
    document.getElementById('posrow').style.display = ax === 'sel' || ax === 'pick' ? 'none' : 'flex';
    document.getElementById('hint').style.display = ax === 'pick' ? 'block' : 'none';
    document.getElementById('mrow').style.display = document.getElementById('copy').checked ? 'flex' : 'none';
  }
  upd();
  function ok() {
    if (sent) return;
    sent = true;
    sketchup.ok(JSON.stringify({ axis: document.getElementById('axis').value, pos: document.getElementById('pos').value,
      copy: document.getElementById('copy').checked, merge: document.getElementById('merge').checked }));
  }
  document.addEventListener('keydown', function (e) {
    if (e.key === 'Enter') ok();
    if (e.key === 'Escape') sketchup.cancel();
  });
</script>
</body></html>
        HTML
        dlg = UI::HtmlDialog.new(dialog_title: 'GD Tools — Mirror', preferences_key: 'GD_Tools_MirrorDialog',
                                 scrollable: false, resizable: false, width: 400, height: 360,
                                 style: UI::HtmlDialog::STYLE_DIALOG)
        dlg.set_html(html)
        dlg.add_action_callback('cancel') { |_c| dlg.close }
        dlg.add_action_callback('ok') do |_c, json|
          d = JSON.parse(json.to_s)
          opts = { axis: %w[sel pick x y z].include?(d['axis']) ? d['axis'] : 'x',
                   pos: %w[min mid max].include?(d['pos']) ? d['pos'] : 'max',
                   copy: d['copy'] ? true : false, merge: d['merge'] ? true : false }
          opts.each { |k, v| Sketchup.write_default(PREF, k.to_s, v) unless k == :axis && v == 'sel' }
          dlg.close
          if opts[:axis] == 'pick'
            GD::Tools.later { Sketchup.active_model.select_tool(PickTool.new(opts)) }
          else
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
