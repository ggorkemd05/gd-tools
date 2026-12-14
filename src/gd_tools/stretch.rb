# encoding: UTF-8
require 'sketchup.rb'

module GD
  module Tools
    # Stretch by Area: ekranda çizilen bir alanın (sürükleyerek dikdörtgen ya
    # da tıklayarak çokgen) içinde kalan köşe noktalarını iki nokta arasındaki
    # vektörle taşır; dışarıda kalanlar yerinde durur, aradaki çizgi ve
    # yüzler uzar (AutoCAD STRETCH gibi).
    #  - Tamamen alanın içindeki grup / bileşenler bütün olarak taşınır.
    #  - Alanı kesen grup / bileşenlerin içine girilir, yalnızca alandaki
    #    noktaları uzatılır (birden fazla kopyası olanlar önce tekilleştirilir).
    #  - Mesafe ya da "x;y;z" vektörü yazılabilir; ok tuşları eksene kilitler.
    module Stretch
      # Ekran çokgeni içinde mi (ışın sayımı)
      def self.in_poly?(x, y, poly)
        inside = false
        j = poly.length - 1
        poly.each_with_index do |(xi, yi), i|
          xj, yj = poly[j]
          if (yi > y) != (yj > y) && x < (xj - xi) * (y - yi) / (yj - yi).to_f + xi
            inside = !inside
          end
          j = i
        end
        inside
      end

      def self.box_overlap?(a, b)
        a[0] <= b[2] && b[0] <= a[2] && a[1] <= b[3] && b[1] <= a[3]
      end

      def self.bbox2d(pts)
        xs = pts.map { |p| p[0] }
        ys = pts.map { |p| p[1] }
        [xs.min, ys.min, xs.max, ys.max]
      end

      def self.empty_plan
        { moves: [], insts: [], cps: [] }
      end

      def self.plan_size(pl)
        pl[:moves].sum { |m| m[1].length } + pl[:insts].length + pl[:cps].length
      end

      def self.shared?(inst)
        inst.definition.count_instances > 1
      end

      # Bir bağlamdaki taşınacak varlıkları topla.
      #  pred  : dünya noktası alanın içinde mi
      #  maybe : 8 köşesi verilen kutu alana değebilir mi (hızlı eleme)
      #  uniq  : alanı kesen ve birden fazla kopyası olan grup / bileşenleri tekilleştir
      def self.collect(ents, tr, pred, maybe, uniq, plan = empty_plan)
        verts = {}
        ents.each do |e|
          case e
          when Sketchup::Edge
            e.vertices.each { |v| verts[v] = true if !verts.key?(v) && pred.call(v.position.transform(tr)) }
          when Sketchup::Group, Sketchup::ComponentInstance
            next if e.hidden?
            ttr = tr * e.transformation
            b = e.definition.bounds
            corners = (0..7).map { |i| b.corner(i).transform(ttr) }
            inside = corners.count { |p| pred.call(p) }
            if inside == 8
              plan[:insts] << [e, tr]
            elsif maybe.call(corners)
              sub = collect(e.definition.entities, ttr, pred, maybe, false)
              next if plan_size(sub).zero?
              if uniq && shared?(e)
                e.make_unique
                sub = collect(e.definition.entities, ttr, pred, maybe, true)
              elsif uniq
                sub = collect(e.definition.entities, ttr, pred, maybe, true)
              end
              plan[:moves].concat(sub[:moves])
              plan[:insts].concat(sub[:insts])
              plan[:cps].concat(sub[:cps])
            end
          when Sketchup::ConstructionPoint
            plan[:cps] << [e, ents, tr] if pred.call(e.position.transform(tr))
          end
        end
        plan[:moves] << [ents, verts.keys, tr] unless verts.empty?
        plan
      end

      # Planı dünya vektörüyle uygula (her bağlamda kendi eksenlerine çevrilir)
      def self.apply(plan, vec)
        plan[:moves].each do |ents, vs, tr|
          vs = vs.select(&:valid?)
          next if vs.empty?
          lv = vec.transform(tr.inverse)
          ents.transform_by_vectors(vs, Array.new(vs.length) { lv })
        end
        plan[:insts].each do |inst, tr|
          next unless inst.valid?
          inst.transform!(Geom::Transformation.translation(vec.transform(tr.inverse)))
        end
        plan[:cps].each do |cp, ents, tr|
          next unless cp.valid?
          ents.transform_entities(Geom::Transformation.translation(vec.transform(tr.inverse)), cp)
        end
      end

      # Önizleme için: taşınan köşelere bağlı çizgiler (dünya koordinatı)
      def self.preview_segments(plan, limit = 4000)
        segs = []
        plan[:moves].each do |ents, vs, tr|
          set = {}
          vs.each { |v| set[v] = true }
          vs.flat_map(&:edges).uniq.each do |e|
            break if segs.length >= limit
            segs << [e.start.position.transform(tr), set[e.start], e.end.position.transform(tr), set[e.end]]
          end
        end
        segs
      end

      # Taşınacak köşeler (dünya koordinatı)
      def self.moved_points(plan, limit = 20_000)
        out = []
        plan[:moves].each do |_ents, vs, tr|
          vs.each do |v|
            break if out.length >= limit
            out << v.position.transform(tr)
          end
        end
        plan[:cps].each { |cp, _e, tr| out << cp.position.transform(tr) }
        out
      end

      # Bütün olarak taşınacak grup / bileşenlerin kutu kenarları (dünya)
      def self.instance_boxes(plan)
        idx = [[0, 1], [1, 3], [3, 2], [2, 0], [4, 5], [5, 7], [7, 6], [6, 4], [0, 4], [1, 5], [2, 6], [3, 7]]
        plan[:insts].flat_map do |inst, tr|
          b = inst.definition.bounds
          t = tr * inst.transformation
          c = (0..7).map { |i| b.corner(i).transform(t) }
          idx.flat_map { |i, j| [c[i], c[j]] }
        end
      end

      # ------------------------------------------------------------------
      # Araç
      # ------------------------------------------------------------------
      class Tool
        def initialize
          @ip = Sketchup::InputPoint.new
          @ip1 = Sketchup::InputPoint.new
          reset
        end

        def reset
          abort_op
          @state = :area
          @poly = []
          @drag0 = nil
          @mouse = nil
          @plan = nil
          @segs = []
          @vpts = []
          @boxes = []
          @lock = nil
          @p1 = nil
          @p2 = nil
          status
        end

        def abort_op
          return unless @op
          Sketchup.active_model.abort_operation
          @op = false
        end

        def status
          Sketchup.status_text = case @state
                                 when :area
                                   if @poly.length > 1
                                     'Çokgen alan: köşelere tıklayın, çift tıklama ya da Enter ile kapatın (Backspace: son noktayı sil, Esc: vazgeç)'
                                   else
                                     'Uzatılacak alanı seçin: sürükleyerek dikdörtgen ya da tıklayarak çokgen çizin.'
                                   end
                                 when :from then 'Başlangıç noktasına tıklayın.'
                                 when :to then 'Bitiş noktasına tıklayın ya da mesafeyi / x;y;z vektörünü yazın. Ok tuşları: eksene kilitle (→ kırmızı, ← yeşil, ↑ mavi, ↓ serbest)'
                                 end
          Sketchup.vcb_label = 'Mesafe'
        end

        def activate
          status
        end

        def deactivate(view)
          abort_op
          view.invalidate
        end

        def resume(view)
          status
          view.invalidate
        end

        def onCancel(_reason, view)
          if @state == :area && @poly.length > 1
            @poly.clear
          else
            reset
          end
          status
          view.invalidate
        end

        def enableVCB?
          @state == :to
        end

        # ---- alan ----
        def onLButtonDown(_flags, x, y, view)
          case @state
          when :area
            @drag0 = [x, y] if @poly.empty?
          when :from
            @ip1.copy!(@ip)
            @p1 = @ip1.position
            @state = :to
            status
          when :to
            finish(view, target(view))
          end
          view.invalidate
        end

        def onLButtonUp(_flags, x, y, view)
          # Uzatmayı bitiren tıklamanın bırakılması yeni alanın ilk noktası sayılmasın
          if @skip_up
            @skip_up = false
            return
          end
          return unless @state == :area
          if @drag0 && (x - @drag0[0]).abs + (y - @drag0[1]).abs > 6
            x0, y0 = @drag0
            @poly = [[x0, y0], [x, y0], [x, y], [x0, y]]
            @drag0 = nil
            close_area(view)
          else
            @drag0 = nil
            @poly << [x, y]
            status
          end
          view.invalidate
        end

        def onLButtonDoubleClick(_flags, _x, _y, view)
          close_area(view) if @state == :area
        end

        def onReturn(view)
          close_area(view) if @state == :area
        end

        def onKeyDown(key, _repeat, _flags, view)
          if @state == :area && key == 8 # Backspace
            @poly.pop
            view.invalidate
            return true
          end
          return false unless @state == :to
          @lock = case key
                  when VK_RIGHT then X_AXIS
                  when VK_LEFT then Y_AXIS
                  when VK_UP then Z_AXIS
                  when VK_DOWN then nil
                  else return false
                  end
          view.invalidate
          true
        end

        def close_area(view)
          pts = @poly.uniq
          if pts.length < 3
            UI.beep
            return
          end
          @poly = pts
          box = Stretch.bbox2d(pts)
          pred = lambda do |p|
            s = view.screen_coords(p)
            Stretch.in_poly?(s.x, s.y, pts)
          end
          maybe = lambda do |corners|
            sc = corners.map { |p| s = view.screen_coords(p); [s.x, s.y] }
            Stretch.box_overlap?(Stretch.bbox2d(sc), box)
          end
          model = Sketchup.active_model
          model.start_operation('GD Tools: Stretch', true)
          @op = true
          tr = model.edit_transform
          @plan = Stretch.collect(model.active_entities, tr, pred, maybe, true)
          n = Stretch.plan_size(@plan)
          if n.zero?
            abort_op
            @poly = []
            Sketchup.status_text = 'Alanın içinde taşınacak nokta yok. Yeniden çizin.'
            UI.beep
            view.invalidate
            return
          end
          @segs = Stretch.preview_segments(@plan)
          @vpts = Stretch.moved_points(@plan)
          @boxes = Stretch.instance_boxes(@plan)
          @poly = []
          @state = :from
          status
          view.invalidate
        end

        # ---- nokta seçimi ----
        def target(_view)
          return nil unless @ip.valid?
          p = @ip.position
          return p unless @lock && @p1
          v = p - @p1
          d = v.dot(@lock)
          @p1.offset(@lock, d)
        end

        def onMouseMove(_flags, x, y, view)
          @mouse = [x, y]
          case @state
          when :from
            @ip.pick(view, x, y)
            view.tooltip = @ip.tooltip
          when :to
            @ip.pick(view, x, y, @ip1)
            view.tooltip = @ip.tooltip
            @p2 = target(view)
            Sketchup.vcb_value = (@p1 && @p2 ? @p1.distance(@p2) : 0).to_l.to_s
          end
          view.invalidate
        end

        def onUserText(text, view)
          return unless @state == :to && @p1
          parts = text.split(';').map(&:strip)
          vec = nil
          if parts.length == 3
            vals = parts.map { |t| GD::Tools.parse_length(t) }
            return UI.messagebox("Vektör okunamadı: #{text}\nÖrnek: 50cm;0;0") if vals.any?(&:nil?)
            vec = Geom::Vector3d.new(*vals)
          else
            len = GD::Tools.parse_length(text)
            return UI.messagebox("Mesafe okunamadı: #{text}") if len.nil? || len.zero?
            dir = @lock || (@p2 ? @p2 - @p1 : nil)
            return UI.messagebox('Önce fareyle yönü gösterin, sonra mesafeyi yazın.') unless dir && dir.valid? && dir.length > 0
            dir = dir.normalize
            if @lock && @p2 && (@p2 - @p1).dot(dir) < 0
              dir = dir.reverse
            end
            vec = Geom::Vector3d.new(dir.x * len, dir.y * len, dir.z * len)
          end
          finish(view, @p1.offset(vec))
          @skip_up = false
        end

        def finish(view, p2)
          return UI.beep unless p2 && @p1
          vec = p2 - @p1
          if vec.length.to_f < 1e-9
            UI.beep
            return
          end
          Stretch.apply(@plan, vec)
          Sketchup.active_model.commit_operation
          @op = false
          n = Stretch.plan_size(@plan)
          reset
          @skip_up = true
          Sketchup.status_text = "Stretch tamamlandı: #{n} öğe #{vec.length.to_l} taşındı. Yeni alan çizebilirsiniz. Ctrl+Z ile geri alınır."
          view.invalidate
        end

        def getMenu(menu)
          case @state
          when :area
            menu.add_item('Çokgeni kapat') { close_area(Sketchup.active_model.active_view) } if @poly.length > 2
            menu.add_item('Son noktayı sil') { @poly.pop; Sketchup.active_model.active_view.invalidate } unless @poly.empty?
          else
            menu.add_item('Alanı yeniden çiz') { reset; Sketchup.active_model.active_view.invalidate }
          end
          menu.add_item('Vazgeç') { Sketchup.active_model.select_tool(nil) }
        end

        def draw(view)
          col = Sketchup::Color.new(255, 120, 0)
          # Alan
          pts = @poly.map { |x, y| Geom::Point3d.new(x, y, 0) }
          if @state == :area && @drag0 && @mouse
            x0, y0 = @drag0
            x1, y1 = @mouse
            pts = [[x0, y0], [x1, y0], [x1, y1], [x0, y1]].map { |x, y| Geom::Point3d.new(x, y, 0) }
          elsif @state == :area && @mouse && !@poly.empty?
            pts += [Geom::Point3d.new(@mouse[0], @mouse[1], 0)]
          end
          if @state == :area && pts.length > 1
            view.drawing_color = col
            view.line_width = 2
            view.line_stipple = '-'
            view.draw2d(@state == :area && @drag0.nil? && @poly.length < 3 ? GL_LINE_STRIP : GL_LINE_LOOP, pts)
            view.line_stipple = ''
          end
          return if @state == :area
          # Seçim: uzayacak çizgiler, taşınacak köşeler ve bütün taşınacak gruplar
          off = @p1 && @p2 ? @p2 - @p1 : nil
          moving = off && off.length > 0
          unless moving
            hi = []
            @segs.each { |a, _ma, b, _mb| hi << a << b }
            view.drawing_color = col
            view.line_width = 3
            view.draw(GL_LINES, hi) unless hi.empty?
          end
          unless @boxes.empty?
            view.drawing_color = col
            view.line_width = 2
            view.line_stipple = '-'
            view.draw(GL_LINES, moving ? @boxes.map { |q| q.offset(off) } : @boxes)
            view.line_stipple = ''
          end
          unless @vpts.empty?
            pts = moving ? @vpts.map { |q| q.offset(off) } : @vpts
            view.draw_points(pts, 8, 2, col)
          end
          if moving
            lines = []
            @segs.each do |a, ma, b, mb|
              lines << (ma ? a.offset(off) : a) << (mb ? b.offset(off) : b)
            end
            view.drawing_color = col
            view.line_width = 1
            view.draw(GL_LINES, lines) unless lines.empty?
            view.line_stipple = '_'
            view.drawing_color = Sketchup::Color.new(80, 80, 80)
            view.draw(GL_LINES, [@p1, @p2])
            view.line_stipple = ''
          end
          @ip.draw(view) if @ip.display?
        end
      end

      def self.start
        Sketchup.active_model.select_tool(Tool.new)
      end
    end
  end
end
