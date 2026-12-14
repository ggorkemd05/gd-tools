# encoding: UTF-8
require 'sketchup.rb'
require 'json'

module GD
  module Tools
    # Pattern: seçimi doğrusal ya da dairesel diziyle çoğaltır (Shapr3D
    # "Pattern"). Yön / eksen kırmızı, yeşil, mavi eksen ya da seçimde ayrıca
    # duran tek bir çizgi / kılavuz çizgi olabilir.
    module Pattern
      X = GD::Tools::Xform
      XC = GD::Tools::XformCore
      PREF = 'GD_Tools_Pattern'.freeze
      AXES = { 'x' => [1.0, 0.0, 0.0], 'y' => [0.0, 1.0, 0.0], 'z' => [0.0, 0.0, 1.0] }.freeze

      def self.settings
        {
          kind: Sketchup.read_default(PREF, 'kind', 'linear').to_s,
          axis: Sketchup.read_default(PREF, 'axis', 'x').to_s,
          count: Sketchup.read_default(PREF, 'count', 4).to_i,
          spacing: Sketchup.read_default(PREF, 'spacing', 100.mm.to_f).to_f,
          angle: Sketchup.read_default(PREF, 'angle', 360.0).to_f,
          mode: Sketchup.read_default(PREF, 'mode', 'pitch').to_s,
          gap: Sketchup.read_default(PREF, 'gap', 0.0).to_f,
          rev: Sketchup.read_default(PREF, 'rev', false) ? true : false
        }
      end

      def self.parse(sel)
        return 'Hiçbir şey seçili değil.' if sel.empty?
        s = X.split_selection(sel, false)
        return 'Çoğaltılacak nesne yok (yalnızca eksen çizgisi seçilmiş).' if s[:objs].empty? && s[:loose].empty?
        s
      end

      def self.corners(items)
        items.flat_map { |e| b = e.bounds; (0..7).map { |i| X.a(b.corner(i)) } }
      end

      # Dönüşümler (orijinal hariç)
      def self.transforms(s, o)
        if o[:axis] == 'sel' && s[:axis]
          p0, d = X.axis_line(s[:axis])
          c = X.a(p0)
          u = X.a(d)
        else
          u = AXES[o[:axis]] || AXES['z']
          c = X.a(X.bounds(s[:objs] + s[:loose]).center)
        end
        if o[:kind] == 'circular'
          XC.circular(c, u, o[:angle], o[:count])
        else
          step = o[:spacing]
          # Boşluk: nesnenin bu yöndeki boyu + aradaki boşluk
          step += XC.extent(corners(s[:objs] + s[:loose]), u) if o[:mode] == 'gap'
          step = -step if o[:rev]
          XC.linear(u, step, o[:count])
        end
      end

      def self.run(o)
        model = Sketchup.active_model
        s = parse(model.selection.to_a)
        return alert(s) if s.is_a?(String)
        arrs = transforms(s, o)
        model.start_operation('GD Tools: Pattern', true)
        begin
          made = X.place_many(model.active_entities, s[:objs], s[:loose], arrs, true)
          model.commit_operation
          live = made.select { |e| e.respond_to?(:valid?) && e.valid? && X.inst?(e) }
          model.selection.add(live) unless live.empty?
          Sketchup.status_text = "Pattern tamamlandı: #{o[:count]} adet (#{o[:count] - 1} kopya). Ctrl+Z ile geri alınır."
        rescue => e
          model.abort_operation
          UI.messagebox("Pattern başarısız oldu, işlem geri alındı:\n#{e.message}")
        end
      end

      def self.alert(why)
        UI.messagebox("#{why}\n\nPattern için çoğaltılacak grupları / bileşenleri ya da çizimi seçin.\n" \
                      'Belirli bir yön ya da dönme ekseni için tek başına duran bir çizgiyi ya da kılavuz çizgiyi Shift ile birlikte seçin.')
        nil
      end

      def self.start
        s = parse(Sketchup.active_model.selection.to_a)
        return alert(s) if s.is_a?(String)
        st = settings
        st[:axis] = 'sel' if s[:axis]
        st[:axis] = 'z' if st[:axis] == 'sel' && !s[:axis]
        h = GD::Tools.method(:h)
        info = "#{s[:objs].length} nesne#{s[:loose].empty? ? '' : ' + gruplanmamış çizim'} çoğaltılacak."
        info += ' Seçimdeki tek çizgi yön / eksen olarak kullanılabilir.' if s[:axis]
        opt = lambda { |v, label, cur| "<option value=\"#{v}\"#{cur == v ? ' selected' : ''}>#{label}</option>" }
        axes = ''
        axes += opt.call('sel', 'Seçili çizgi', st[:axis]) if s[:axis]
        axes += opt.call('x', 'Kırmızı (X)', st[:axis]) + opt.call('y', 'Yeşil (Y)', st[:axis]) + opt.call('z', 'Mavi (Z)', st[:axis])
        kinds = opt.call('linear', 'Doğrusal', st[:kind]) + opt.call('circular', 'Dairesel', st[:kind])
        modes = opt.call('pitch', 'Aralık (aynı noktadan aynı noktaya)', st[:mode]) + opt.call('gap', 'Boşluk (nesneler arası)', st[:mode])
        html = <<-HTML
<!DOCTYPE html>
<html><head><meta charset="utf-8">
<style>
  * { box-sizing: border-box; }
  body { margin: 0; padding: 16px 20px 12px; font: 13px -apple-system, "Segoe UI", sans-serif;
         background: #ececec; color: #222; display: flex; flex-direction: column; min-height: 100vh; }
  .info { font-size: 12px; color: #555; margin-bottom: 10px; line-height: 1.4; }
  .row { display: flex; align-items: center; justify-content: space-between; padding: 7px 0; }
  input[type=text] { width: 120px; padding: 4px 6px; font-size: 13px; border: 1px solid #aaa; border-radius: 4px; }
  select { font-size: 13px; padding: 3px 4px; border: 1px solid #aaa; border-radius: 4px; background: #fff; width: 140px; }
  .err { color: #c0392b; font-size: 12px; min-height: 14px; }
  .btns { display: flex; justify-content: flex-end; gap: 10px; margin-top: 14px; }
  button { padding: 6px 18px; font-size: 13px; border-radius: 6px; border: 1px solid #aaa; background: #fff; cursor: pointer; }
  button.ok { background: #2f7cf6; color: #fff; border-color: #2f7cf6; }
  .footer { margin-top: auto; padding-top: 12px; text-align: center; font-size: 11px; color: #888; }
</style></head>
<body>
  <div class="info">#{h.call(info)}</div>
  <label class="row"><span>Tür</span><select id="kind" onchange="upd()">#{kinds}</select></label>
  <label class="row"><span id="axl">Yön</span><select id="axis">#{axes}</select></label>
  <label class="row"><span>Adet (orijinal dahil)</span><input type="text" id="count" value="#{st[:count]}"></label>
  <label class="row" id="mrow"><span>Ölçü</span><select id="mode" onchange="upd()" style="width:200px">#{modes}</select></label>
  <label class="row" id="srow"><span>Aralık</span><input type="text" id="spacing" value="#{h.call(st[:spacing].to_l.to_s)}"></label>
  <label class="row" id="grow"><span>Boşluk (0 = bitişik)</span><input type="text" id="gap" value="#{h.call(st[:gap].to_l.to_s)}"></label>
  <label class="row" id="rrow"><span>Ters yön</span><input type="checkbox" id="rev"#{st[:rev] ? ' checked' : ''}></label>
  <label class="row" id="arow"><span>Toplam açı (derece)</span><input type="text" id="angle" value="#{st[:angle].round(3)}"></label>
  <div class="err" id="err"></div>
  <div class="btns">
    <button onclick="sketchup.cancel()">Vazgeç</button>
    <button class="ok" onclick="ok()">Uygula</button>
  </div>
  <div class="footer">Created by GD</div>
<script>
  var sent = false;
  function upd() {
    var c = document.getElementById('kind').value === 'circular';
    var gp = document.getElementById('mode').value === 'gap';
    ['mrow', 'rrow'].forEach(function (id) { document.getElementById(id).style.display = c ? 'none' : 'flex'; });
    document.getElementById('srow').style.display = c || gp ? 'none' : 'flex';
    document.getElementById('grow').style.display = c || !gp ? 'none' : 'flex';
    document.getElementById('arow').style.display = c ? 'flex' : 'none';
    document.getElementById('axl').textContent = c ? 'Dönme ekseni' : 'Yön';
  }
  upd();
  function ok() {
    if (sent) return;
    sent = true;
    var g = function (id) { return document.getElementById(id).value; };
    sketchup.ok(JSON.stringify({ kind: g('kind'), axis: g('axis'), count: g('count'), spacing: g('spacing'), angle: g('angle'),
      mode: g('mode'), gap: g('gap'), rev: document.getElementById('rev').checked }));
  }
  function showError(m) { sent = false; document.getElementById('err').textContent = m; }
  document.addEventListener('keydown', function (e) {
    if (e.key === 'Enter') ok();
    if (e.key === 'Escape') sketchup.cancel();
  });
</script>
</body></html>
        HTML
        dlg = UI::HtmlDialog.new(dialog_title: 'GD Tools — Pattern', preferences_key: 'GD_Tools_PatternDialog',
                                 scrollable: false, resizable: false, width: 400, height: 420,
                                 style: UI::HtmlDialog::STYLE_DIALOG)
        dlg.set_html(html)
        dlg.add_action_callback('cancel') { |_c| dlg.close }
        dlg.add_action_callback('ok') do |_c, json|
          d = JSON.parse(json.to_s)
          kind = d['kind'] == 'circular' ? 'circular' : 'linear'
          count = d['count'].to_s.to_i
          mode = d['mode'] == 'gap' ? 'gap' : 'pitch'
          sp = GD::Tools.parse_length(mode == 'gap' ? d['gap'] : d['spacing'])
          ang = d['angle'].to_s.tr(',', '.').to_f
          err = if count < 2 || count > 1000 then 'Adet 2 ile 1000 arasında olmalı.'
                elsif kind == 'linear' && mode == 'pitch' && (sp.nil? || sp.zero?) then 'Aralık okunamadı. Örnek: 50 cm (eksi değer ters yöne)'
                elsif kind == 'linear' && mode == 'gap' && sp.nil? then 'Boşluk okunamadı. Örnek: 5 cm (0 = bitişik)'
                elsif kind == 'circular' && (ang <= 0 || ang > 360) then 'Açı 0 ile 360 arasında olmalı.'
                end
          if err
            dlg.execute_script("showError(#{err.to_json})")
          else
            o = { kind: kind, axis: %w[sel x y z].include?(d['axis']) ? d['axis'] : 'x', count: count,
                  spacing: sp.to_f, angle: ang, mode: mode, rev: d['rev'] ? true : false }
            Sketchup.write_default(PREF, mode == 'gap' ? 'gap' : 'spacing', sp.to_f) if kind == 'linear'
            o2 = o.reject { |k, _| k == :spacing }
            o2.each { |k, v| Sketchup.write_default(PREF, k.to_s, v) unless k == :axis && v == 'sel' }
            dlg.close
            GD::Tools.later { run(o) }
          end
        end
        dlg.center
        dlg.show
        dlg
      end
    end
  end
end
