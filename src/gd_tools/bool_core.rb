# encoding: UTF-8
# Boolean çekirdeği — SketchUp'tan bağımsız, test edilebilir.
#
# Bir noktanın bir üçgen ağının "içinde" olup olmadığını ışın sayımıyla
# bulur: noktadan 7 farklı yönde ışın gönderilir, her ışının ağı kaç kez
# kestiği sayılır; tek sayıda kesen ışınlar çoğunluktaysa nokta içeridedir.
# Yüzey yönlerine (ters dönmüş yüzeyler) bakmaz; ağ tam kapalı olmasa da
# (bir yüzü eksik kutu vb.) çoğunluk oyu doğru sonuca yakınsar.
# Üçgenler bir BVH ağacında tutulur, böylece büyük modellerde de hızlıdır.

module GD
  module Tools
    module BoolCore
      # Eksenlere ve birbirine hizalı olmayan 7 yön (kenar / köşe üstüne
      # denk gelip yanlış sayma olasılığını azaltır)
      DIRS = [
        [0.5773, 0.5779, 0.5767], [-0.6181, 0.3820, 0.6870], [0.2127, -0.8519, 0.4786],
        [-0.3333, -0.6667, -0.6667], [0.8090, 0.0618, -0.5847], [-0.0731, 0.9271, -0.3676],
        [-0.8944, -0.2236, 0.3873]
      ].map { |d| l = Math.sqrt(d.sum { |x| x * x }); d.map { |x| x / l } }.freeze

      module_function

      def sub(a, b)
        [a[0] - b[0], a[1] - b[1], a[2] - b[2]]
      end

      def dot(a, b)
        a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
      end

      def cross(a, b)
        [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]]
      end

      # Üçgen ağı + BVH
      class Mesh
        LEAF = 4
        attr_reader :count

        # tris: [[p0, p1, p2], ...] (noktalar [x, y, z])
        def initialize(tris)
          @v0 = []
          @e1 = []
          @e2 = []
          @lo = []
          @hi = []
          tris.each do |a, b, c|
            @v0 << a
            @e1 << BoolCore.sub(b, a)
            @e2 << BoolCore.sub(c, a)
            @lo << [[a[0], b[0], c[0]].min, [a[1], b[1], c[1]].min, [a[2], b[2], c[2]].min]
            @hi << [[a[0], b[0], c[0]].max, [a[1], b[1], c[1]].max, [a[2], b[2], c[2]].max]
          end
          @count = tris.length
          @nodes = []
          @order = (0...@count).to_a
          build(0, @count) if @count > 0
        end

        def empty?
          @count.zero?
        end

        def bounds
          return nil if empty?
          [@nodes[0][0], @nodes[0][1]]
        end

        # Nokta ağın içinde mi?
        def inside?(p, tol = 0.0)
          return false if empty?
          lo, hi = @nodes[0][0], @nodes[0][1]
          3.times { |i| return false if p[i] < lo[i] - tol || p[i] > hi[i] + tol }
          votes = 0
          DIRS.each_with_index do |d, k|
            votes += 1 if hits(p, d).odd?
            # Çoğunluk kesinleştiyse erken çık
            remaining = DIRS.length - k - 1
            return true if votes >= 4
            return false if votes + remaining < 4
          end
          false
        end

        # Işının (o + t·d, t > 0) ağı kaç kez kestiği
        def hits(o, d)
          inv = d.map { |x| x.abs < 1e-12 ? 1e12 : 1.0 / x }
          n = 0
          stack = [0]
          until stack.empty?
            node = @nodes[stack.pop]
            next unless ray_box?(o, inv, node[0], node[1])
            if node[2] # yaprak
              (node[2]...node[3]).each do |k|
                n += 1 if ray_tri?(o, d, @order[k])
              end
            else
              stack << node[4] << node[5]
            end
          end
          n
        end

        private

        def build(from, to)
          lo = [Float::INFINITY] * 3
          hi = [-Float::INFINITY] * 3
          (from...to).each do |k|
            i = @order[k]
            3.times do |a|
              lo[a] = @lo[i][a] if @lo[i][a] < lo[a]
              hi[a] = @hi[i][a] if @hi[i][a] > hi[a]
            end
          end
          idx = @nodes.length
          if to - from <= LEAF
            @nodes << [lo, hi, from, to]
            return idx
          end
          @nodes << nil
          axis = (0..2).max_by { |a| hi[a] - lo[a] }
          part = @order[from...to].sort_by { |i| @lo[i][axis] + @hi[i][axis] }
          @order[from...to] = part
          mid = (from + to) / 2
          left = build(from, mid)
          right = build(mid, to)
          @nodes[idx] = [lo, hi, nil, nil, left, right]
          idx
        end

        def ray_box?(o, inv, lo, hi)
          tmin = -Float::INFINITY
          tmax = Float::INFINITY
          3.times do |a|
            t1 = (lo[a] - o[a]) * inv[a]
            t2 = (hi[a] - o[a]) * inv[a]
            t1, t2 = t2, t1 if t1 > t2
            tmin = t1 if t1 > tmin
            tmax = t2 if t2 < tmax
            return false if tmax < tmin || tmax < 0
          end
          true
        end

        # Möller–Trumbore
        def ray_tri?(o, d, i)
          e1 = @e1[i]
          e2 = @e2[i]
          pv = BoolCore.cross(d, e2)
          det = BoolCore.dot(e1, pv)
          return false if det.abs < 1e-14
          inv = 1.0 / det
          tv = BoolCore.sub(o, @v0[i])
          u = BoolCore.dot(tv, pv) * inv
          return false if u < 0.0 || u > 1.0
          qv = BoolCore.cross(tv, e1)
          v = BoolCore.dot(d, qv) * inv
          return false if v < 0.0 || u + v > 1.0
          BoolCore.dot(e2, qv) * inv > 1e-9
        end
      end

      # İşlem sonucunda bir noktada malzeme var mı?
      def material?(op, in_a, in_b)
        case op
        when :subtract then in_a && !in_b
        when :union then in_a || in_b
        else in_a && in_b # :intersect
        end
      end

      # Bir yüzün sonuçta kalıp kalmayacağı ve ters çevrilip çevrilmeyeceği.
      #  own_p/own_m : yüzün sahibinin (A ya da B) normal yönünde / tersinde
      #                hemen yanındaki noktada içi dolu mu
      #  oth_p/oth_m : aynı noktalar diğer nesnenin içinde mi
      #  from_a      : yüz A'dan mı (çıkarmada A ana nesne, B kesici)
      # Dönüş: [kalsın_mı, ters_çevrilsin_mi]
      def decide(op, from_a, own_p, own_m, oth_p, oth_m)
        if own_p != own_m
          # Sahibinin hacim sınırı: sonuçta malzeme iki yanda farklıysa kalır
          ap, am = from_a ? [own_p, own_m] : [oth_p, oth_m]
          bp, bm = from_a ? [oth_p, oth_m] : [own_p, own_m]
          rp = material?(op, ap, bp)
          rm = material?(op, am, bm)
          [rp != rm, rp] # normal malzemenin dışına baksın
        elsif own_p
          # Sahibinin içinde kalan bölme yüzeyi: çıkarmada ana nesnenin
          # kesiciye değmeyen iç duvarları korunur, diğer durumlarda silinir
          [op == :subtract && from_a && !oth_p && !oth_m, false]
        else
          # Açık yüzey (hacim sınırı değil)
          inside = oth_p && oth_m
          keep = case op
                 when :subtract then from_a && !inside
                 when :union then !inside
                 else inside
                 end
          [keep, false]
        end
      end
    end
  end
end
