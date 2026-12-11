# encoding: UTF-8
# Loft — SketchUp'tan bağımsız çekirdek (noktalar [x, y, z] dizileri).
#
#  - resample: kapalı bir çokgeni çevre uzunluğuna göre n noktaya böler;
#    köşeler korunur (her kenara uzunluğuyla orantılı nokta düşer).
#  - align: ikinci halkanın başlangıç noktasını ve dönüş yönünü, birinciyle
#    karşılıklı noktalar arası toplam uzaklık en küçük olacak şekilde seçer
#    (bükülmesiz geçiş).
#  - catmull: üç ya da daha fazla profilde yumuşak geçiş için Catmull-Rom.

module GD
  module Tools
    module LoftCore
      module_function

      def sub(a, b)
        [a[0] - b[0], a[1] - b[1], a[2] - b[2]]
      end

      def add(a, b)
        [a[0] + b[0], a[1] + b[1], a[2] + b[2]]
      end

      def mul(a, s)
        [a[0] * s, a[1] * s, a[2] * s]
      end

      def len(a)
        Math.sqrt(a[0] * a[0] + a[1] * a[1] + a[2] * a[2])
      end

      def dist(a, b)
        len(sub(a, b))
      end

      def centroid(pts)
        s = pts.reduce([0.0, 0.0, 0.0]) { |acc, p| add(acc, p) }
        mul(s, 1.0 / pts.length)
      end

      # Kapalı çokgeni n noktaya böl. Her kenara en az 0 ek nokta; köşeler
      # korunur (n >= köşe sayısı olmalı).
      def resample(pts, n)
        m = pts.length
        return pts.map(&:dup) if n <= m
        lens = (0...m).map { |i| dist(pts[i], pts[(i + 1) % m]) }
        total = lens.sum
        extra = n - m
        # Kenar başına ek nokta sayısı: uzunlukla orantılı, en büyük kalan yöntemi
        raw = lens.map { |l| total > 0 ? l / total * extra : extra.to_f / m }
        cnt = raw.map(&:floor)
        rest = extra - cnt.sum
        raw.each_with_index.sort_by { |r, i| [-(r - r.floor), i] }.first(rest).each { |_r, i| cnt[i] += 1 }
        out = []
        m.times do |i|
          a = pts[i]
          b = pts[(i + 1) % m]
          k = cnt[i]
          out << a.dup
          (1..k).each { |j| out << add(a, mul(sub(b, a), j.to_f / (k + 1))) }
        end
        out
      end

      # b halkasını a'ya hizala: dönüş yönü + başlangıç kaydırması.
      # Merkezler çıkarılarak karşılaştırılır (profiller farklı yerlerde olabilir).
      def align(a, b)
        n = a.length
        ca = centroid(a)
        cb = centroid(b)
        ra = a.map { |p| sub(p, ca) }
        best = nil
        [b, b.reverse].each do |cand|
          rb = cand.map { |p| sub(p, cb) }
          n.times do |s|
            cost = 0.0
            n.times { |i| cost += dist(ra[i], rb[(i + s) % n])**2 }
            best = [cost, cand.rotate(s)] if best.nil? || cost < best[0]
          end
        end
        best[1]
      end

      # Catmull-Rom (merkezcil olmayan, t ∈ [0, 1], p1 → p2)
      def catmull(p0, p1, p2, p3, t)
        t2 = t * t
        t3 = t2 * t
        (0..2).map do |k|
          0.5 * ((2 * p1[k]) + (-p0[k] + p2[k]) * t +
                 (2 * p0[k] - 5 * p1[k] + 4 * p2[k] - p3[k]) * t2 +
                 (-p0[k] + 3 * p1[k] - 3 * p2[k] + p3[k]) * t3)
        end
      end

      # Halkalar dizisi -> ara halkalar dahil tüm halkalar.
      # steps: iki profil arasındaki ara bölüm sayısı (1 = düz geçiş).
      def rings(rs, steps, smooth)
        return rs if steps <= 1 || rs.length < 2
        out = []
        (rs.length - 1).times do |i|
          steps.times do |s|
            t = s.to_f / steps
            if smooth && rs.length > 2
              # Uçlarda hayalet profil: yansıtılmış komşu (düz dizilim düz kalır)
              out << rs[i].each_index.map do |j|
                p1 = rs[i][j]
                p2 = rs[i + 1][j]
                p0 = i > 0 ? rs[i - 1][j] : sub(mul(p1, 2), p2)
                p3 = i + 2 < rs.length ? rs[i + 2][j] : sub(mul(p2, 2), p1)
                catmull(p0, p1, p2, p3, t)
              end
            else
              out << rs[i].each_index.map { |j| add(rs[i][j], mul(sub(rs[i + 1][j], rs[i][j]), t)) }
            end
          end
        end
        out << rs.last
        out
      end

      # Profilleri merkezlerine göre bir uçtan başlayıp en yakın komşuyla sırala
      def order(cents)
        n = cents.length
        return (0...n).to_a if n < 3
        # En uzak iki merkezden biri uç kabul edilir
        a, = (0...n).to_a.combination(2).max_by { |i, j| dist(cents[i], cents[j]) }
        seq = [a]
        left = (0...n).to_a - [a]
        until left.empty?
          nx = left.min_by { |j| dist(cents[seq.last], cents[j]) }
          seq << nx
          left.delete(nx)
        end
        seq
      end
    end
  end
end
