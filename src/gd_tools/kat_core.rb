# encoding: UTF-8
# Kat sayısına göre yükseltme — SketchUp'tan bağımsız çekirdek:
# DXF okuma, yazıdan kat sayısı çıkarma, nokta-çokgen eşleştirme.

module GD
  module Tools
    module KatCore
      module_function

      # DXF $INSUNITS -> inç çarpanı
      UNIT_TO_INCH = {
        1 => 1.0, 2 => 12.0, 3 => 63_360.0, 4 => 1.0 / 25.4, 5 => 1.0 / 2.54,
        6 => 39.37007874, 7 => 39_370.07874, 8 => 1e-6, 9 => 0.001, 10 => 36.0
      }.freeze

      ROMAN = { 'I' => 1, 'V' => 5, 'X' => 10, 'L' => 50, 'C' => 100 }.freeze

      # ----------------------------------------------------------------
      # DXF okuma
      # ----------------------------------------------------------------
      def read_text_file(path)
        data = File.binread(path)
        if data.start_with?('AutoCAD Binary DXF')
          raise 'Bu DXF ikili (binary) formatta. AutoCAD\'de "Farklı Kaydet" ile ASCII DXF olarak kaydedin.'
        end
        s = data.dup.force_encoding('UTF-8')
        unless s.valid_encoding?
          s = data.dup.force_encoding('Windows-1254').encode('UTF-8', invalid: :replace, undef: :replace, replace: '?')
        end
        s.sub(/\A\xEF\xBB\xBF/, '')
      end

      def pairs(text)
        lines = text.split(/\r?\n/)
        out = []
        i = 0
        while i + 1 < lines.length
          code = lines[i].strip
          if code =~ /\A-?\d+\z/
            out << [code.to_i, lines[i + 1]]
            i += 2
          else
            i += 1
          end
        end
        out
      end

      def decode_unicode(s)
        s.gsub(/\\U\+([0-9A-Fa-f]{4})/) { [Regexp.last_match(1).hex].pack('U') }
      end

      # MTEXT biçim kodlarını temizler
      def clean_mtext(s)
        t = decode_unicode(s.to_s)
        t = t.gsub(/\\[PpNn~]/, ' ')
        t = t.gsub(/\\S([^;]*);/) { Regexp.last_match(1).tr('^#/', '   ') }
        t = t.gsub(/\\[A-Za-z][^;\\{}]*;/, '')
        t = t.gsub(/\\[LlOoKk]/, '')
        t = t.gsub(/%%[A-Za-z]/, '')
        t.delete('{}').strip
      end

      def roman_value(r)
        total = 0
        prev = 0
        r.upcase.reverse.each_char do |c|
          v = ROMAN[c] || 0
          v < prev ? total -= v : (total += v; prev = v)
        end
        total
      end

      # Yazıdan kat sayısı: "5", "5K", "B4", "Z+4", "IV" ...
      def floors_from(text, max_floors = 60)
        t = text.to_s.strip
        return nil if t.empty?
        if (m = t.match(/(\d+(?:[.,]\d+)?)/))
          v = m[1].tr(',', '.').to_f
        elsif (m = t.match(/(?:\A|[^A-Za-z])([IVXLC]+)(?:[^A-Za-z]|\z)/i)) && m[1] =~ /\A[IVXLC]+\z/
          v = roman_value(m[1]).to_f
        else
          return nil
        end
        return nil if v <= 0 || v > max_floors
        v
      end

      def entity_blocks(prs, section)
        out = []
        in_sec = false
        cur = nil
        prs.each_with_index do |(c, v), i|
          if c == 0 && v.strip == 'SECTION'
            nxt = prs[i + 1]
            in_sec = nxt && nxt[0] == 2 && nxt[1].strip == section
            next
          end
          next unless in_sec
          if c == 0
            out << cur if cur
            vs = v.strip
            if vs == 'ENDSEC'
              cur = nil
              in_sec = false
            else
              cur = [vs, []]
            end
          elsif cur
            cur[1] << [c, v]
          end
        end
        out << cur if cur
        out
      end

      def header_insunits(prs)
        prs.each_with_index do |(c, v), i|
          next unless c == 9 && v.strip == '$INSUNITS'
          n = prs[i + 1]
          return n[1].strip.to_i if n
        end
        0
      end

      def num(v)
        v.to_s.strip.to_f
      end

      # Yazının yaklaşık merkezi (eşleştirme için)
      def text_center(type, g)
        h = g[:h] > 0 ? g[:h] : 1.0
        w = [g[:str].length, 1].max * h * 0.7
        rot = g[:rot] * Math::PI / 180.0
        if type == 'MTEXT'
          base = g[:p10]
          a = g[:attach].zero? ? 1 : g[:attach]
          col = (a - 1) % 3
          row = (a - 1) / 3
          dx = [w / 2, 0, -w / 2][col]
          dy = [-h / 2, 0, h / 2][row]
        else
          hj = g[:hj]
          vj = g[:vj]
          base = (hj.zero? && vj.zero?) || g[:p11].nil? ? g[:p10] : g[:p11]
          dx = case hj
               when 1, 4 then 0
               when 2 then -w / 2
               when 3, 5 then 0
               else w / 2
               end
          dy = case vj
               when 2 then 0
               when 3 then -h / 2
               else h / 2
               end
          dy = 0 if hj == 4
        end
        c = Math.cos(rot)
        s = Math.sin(rot)
        [base[0] + dx * c - dy * s, base[1] + dx * s + dy * c]
      end

      def parse_dxf(path, max_floors = 60)
        prs = pairs(read_text_file(path))
        units = header_insunits(prs)
        texts = []
        bb = [Float::INFINITY, Float::INFINITY, -Float::INFINITY, -Float::INFINITY]
        add_bb = lambda do |x, y|
          bb[0] = x if x < bb[0]
          bb[1] = y if y < bb[1]
          bb[2] = x if x > bb[2]
          bb[3] = y if y > bb[3]
        end

        entity_blocks(prs, 'ENTITIES').each do |type, gs|
          next if gs.any? { |c, v| c == 67 && v.strip == '1' } # kağıt alanı
          layer = (gs.find { |c, _| c == 8 } || [8, '0'])[1].strip
          case type
          when 'TEXT', 'ATTRIB', 'MTEXT'
            g = { h: 0.0, rot: 0.0, hj: 0, vj: 0, attach: 0, p10: [0.0, 0.0], p11: nil, str: '' }
            chunks = []
            x11 = nil
            gs.each do |c, v|
              case c
              when 10 then g[:p10][0] = num(v)
              when 20 then g[:p10][1] = num(v)
              when 11 then x11 = num(v)
              when 21 then g[:p11] = [x11 || 0.0, num(v)]
              when 40 then g[:h] = num(v)
              when 50 then g[:rot] = num(v)
              when 72 then g[:hj] = v.strip.to_i
              when 73 then g[:vj] = v.strip.to_i if type == 'TEXT'
              when 74 then g[:vj] = v.strip.to_i if type == 'ATTRIB'
              when 71 then g[:attach] = v.strip.to_i if type == 'MTEXT'
              when 1 then chunks << v
              when 3 then chunks.insert(-1, v) if type == 'MTEXT'
              end
            end
            if type == 'MTEXT' && g[:p11] && g[:rot].zero?
              g[:rot] = Math.atan2(g[:p11][1], g[:p11][0]) * 180.0 / Math::PI
              g[:p11] = nil
            end
            raw = type == 'MTEXT' ? clean_mtext(chunks.join) : decode_unicode(chunks.join).strip
            g[:str] = raw
            texts << {
              layer: layer, raw: raw, value: floors_from(raw, max_floors),
              center: text_center(type, g), ins: g[:p10].dup, h: g[:h]
            }
          when 'LINE'
            v = {}
            gs.each { |c, val| v[c] = num(val) if [10, 20, 11, 21].include?(c) }
            add_bb.call(v[10] || 0, v[20] || 0)
            add_bb.call(v[11] || 0, v[21] || 0)
          when 'LWPOLYLINE', 'VERTEX', 'SPLINE', 'SOLID', '3DFACE'
            x = nil
            gs.each do |c, val|
              if c == 10
                x = num(val)
              elsif c == 20 && x
                add_bb.call(x, num(val))
                x = nil
              end
            end
          when 'CIRCLE', 'ARC'
            v = {}
            gs.each { |c, val| v[c] = num(val) if [10, 20, 40].include?(c) }
            r = v[40] || 0
            add_bb.call((v[10] || 0) - r, (v[20] || 0) - r)
            add_bb.call((v[10] || 0) + r, (v[20] || 0) + r)
          end
        end
        bb = nil if bb[0] == Float::INFINITY
        { units: units, texts: texts, bbox: bb }
      end

      # ----------------------------------------------------------------
      # Nokta - çokgen
      # ----------------------------------------------------------------
      def point_in_poly?(pt, poly)
        x, y = pt
        inside = false
        j = poly.length - 1
        poly.each_with_index do |pi, i|
          pj = poly[j]
          if ((pi[1] > y) != (pj[1] > y)) &&
             (x < (pj[0] - pi[0]) * (y - pi[1]) / (pj[1] - pi[1]).to_f + pi[0])
            inside = !inside
          end
          j = i
        end
        inside
      end

      def dist_to_poly(pt, poly)
        best = Float::INFINITY
        poly.each_with_index do |a, i|
          b = poly[(i + 1) % poly.length]
          dx = b[0] - a[0]
          dy = b[1] - a[1]
          l2 = dx * dx + dy * dy
          t = l2.zero? ? 0.0 : (((pt[0] - a[0]) * dx + (pt[1] - a[1]) * dy) / l2).clamp(0.0, 1.0)
          px = a[0] + dx * t
          py = a[1] + dy * t
          d = Math.hypot(pt[0] - px, pt[1] - py)
          best = d if d < best
        end
        best
      end

      def poly_area(poly)
        s = 0.0
        poly.each_with_index do |p, i|
          q = poly[(i + 1) % poly.length]
          s += p[0] * q[1] - q[0] * p[1]
        end
        (s / 2.0).abs
      end

      # Bina tabanlarını (dış sınır + delikler) hızlı arama dizini
      class PolyIndex
        attr_reader :items

        def initialize(items)
          # items: [{ id:, outer: [[x,y]..], inners: [[..]..] }]
          @items = items
          items.each do |it|
            xs = it[:outer].map { |p| p[0] }
            ys = it[:outer].map { |p| p[1] }
            it[:bb] = [xs.min, ys.min, xs.max, ys.max]
            it[:area] = KatCore.poly_area(it[:outer])
          end
          sizes = items.map { |it| [it[:bb][2] - it[:bb][0], it[:bb][3] - it[:bb][1]].max }.sort
          med = sizes.empty? ? 1.0 : sizes[sizes.length / 2]
          @c = [med * 2.0, 1e-3].max
          @h = {}
          items.each_with_index do |it, i|
            cells(it[:bb]) { |k| (@h[k] ||= []) << i }
          end
        end

        def cells(bb)
          x0 = (bb[0] / @c).floor; y0 = (bb[1] / @c).floor
          x1 = (bb[2] / @c).floor; y1 = (bb[3] / @c).floor
          (x0..x1).each { |i| (y0..y1).each { |j| yield [i, j] } }
        end

        def candidates(pt, r = 0.0)
          res = {}
          cells([pt[0] - r, pt[1] - r, pt[0] + r, pt[1] + r]) do |k|
            (@h[k] || []).each { |i| res[i] = true }
          end
          res.keys
        end

        def inside?(it, pt)
          bb = it[:bb]
          return false if pt[0] < bb[0] || pt[0] > bb[2] || pt[1] < bb[1] || pt[1] > bb[3]
          return false unless KatCore.point_in_poly?(pt, it[:outer])
          it[:inners].none? { |h| KatCore.point_in_poly?(pt, h) }
        end

        # İçinde bulunduğu en küçük taban; yoksa r mesafesindeki en yakın taban
        def locate(pt, r = 0.0)
          ins = candidates(pt).select { |i| inside?(@items[i], pt) }
          return ins.min_by { |i| @items[i][:area] } unless ins.empty?
          return nil if r <= 0
          best = nil
          bd = r
          candidates(pt, r).each do |i|
            d = KatCore.dist_to_poly(pt, @items[i][:outer])
            if d <= bd
              bd = d
              best = i
            end
          end
          best
        end
      end

      # Yazının SketchUp koordinatı
      def map_pt(pt, s, off)
        [pt[0] * s + off[0], pt[1] * s + off[1]]
      end

      def match_texts(texts, index, s, off)
        texts.map do |t|
          c = map_pt(t[:center], s, off)
          i = index.locate(c)
          i ||= index.locate(map_pt(t[:ins], s, off))
          i ||= index.locate(c, [t[:h] * s * 1.5, 0].max)
          i
        end
      end

      def score(texts, index, s, off)
        match_texts(texts, index, s, off).compact.uniq.length
      end

      def centroid(pts)
        return nil if pts.empty?
        [pts.sum { |p| p[0] } / pts.length.to_f, pts.sum { |p| p[1] } / pts.length.to_f]
      end

      def bbox2(pts)
        return nil if pts.empty?
        xs = pts.map { |p| p[0] }
        ys = pts.map { |p| p[1] }
        [xs.min, ys.min, xs.max, ys.max]
      end

      # DXF koordinatlarını SketchUp'a oturtmak için olası hizalamaları dener.
      # Puan: yazı düşen FARKLI bina sayısı (tek büyük yüzey puanı şişiremez).
      # En iyi aday, küçük kaydırmalarla ince ayarlanır.
      def best_alignment(texts, index, dxf_bb, su_bb, units)
        tpts  = texts.map { |t| t[:center] }
        bpts  = index.items.map { |it| [(it[:bb][0] + it[:bb][2]) / 2.0, (it[:bb][1] + it[:bb][3]) / 2.0] }
        t_bb  = bbox2(tpts)
        b_bb  = bbox2(bpts)
        t_c   = centroid(tpts)
        b_c   = centroid(bpts)

        scales = []
        u = UNIT_TO_INCH[units]
        scales << u if u
        scales.concat([39.37007874, 1.0 / 2.54, 1.0 / 25.4, 1.0, 12.0]) unless u
        [[dxf_bb, su_bb], [t_bb, b_bb]].each do |d, q|
          next unless d && q
          wd = d[2] - d[0]; hd = d[3] - d[1]
          ws = q[2] - q[0]; hs = q[3] - q[1]
          scales << (ws / wd + hs / hd) / 2.0 if wd > 0 && hd > 0
        end

        cands = []
        scales.uniq { |x| x.round(9) }.each do |s|
          cands << [s, [0.0, 0.0], 'orijin korunmuş']
          [[dxf_bb, su_bb, 'çizim sınırı'], [t_bb, b_bb, 'yazı/bina sınırı']].each do |d, q, nm|
            next unless d && q
            cands << [s, [q[0] - d[0] * s, q[1] - d[1] * s], "#{nm} sol alt köşe"]
            cands << [s, [(q[0] + q[2]) / 2.0 - (d[0] + d[2]) / 2.0 * s,
                          (q[1] + q[3]) / 2.0 - (d[1] + d[3]) / 2.0 * s], "#{nm} merkezi"]
          end
          cands << [s, [b_c[0] - t_c[0] * s, b_c[1] - t_c[1] * s], 'ağırlık merkezi'] if t_c && b_c
        end

        sample = texts.length > 400 ? texts.each_slice(texts.length / 400 + 1).map(&:first) : texts
        scored = cands.map { |s, off, nm| [score(sample, index, s, off), s, off, nm] }
        best_n, s, off, name = scored.max_by { |a| a[0] }

        # İnce ayar: bina boyutu mertebesinde adımlarla kaydır, adımı küçült
        sizes = index.items.map { |it| [it[:bb][2] - it[:bb][0], it[:bb][3] - it[:bb][1]].max }.sort
        step = sizes.empty? ? 0 : sizes[sizes.length / 2] * 0.5
        min_step = step / 64.0
        iter = 0
        while step > min_step && iter < 120
          iter += 1
          moved = false
          [[1, 0], [-1, 0], [0, 1], [0, -1], [1, 1], [-1, -1], [1, -1], [-1, 1]].each do |dx, dy|
            o2 = [off[0] + dx * step, off[1] + dy * step]
            n = score(sample, index, s, o2)
            next unless n > best_n
            best_n = n
            off = o2
            moved = true
          end
          step /= 2.0 unless moved
        end
        name += ' + ince ayar' if iter > 1
        [s, off, name]
      end
    end
  end
end
