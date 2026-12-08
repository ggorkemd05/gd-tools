# encoding: UTF-8
# Shell (et kalınlığı) — SketchUp'tan bağımsız çekirdek.
#
# Her köşenin yeni konumu: o köşeye bağlı yüzey düzlemlerinin kalınlık kadar
# ötelenmiş hallerinin kesişimi (en küçük kareler). Böylece dik ve eğik
# köşelerde duvar kalınlığı her yerde aynı kalır.

module GD
  module Tools
    module ShellCore
      module_function

      def dot(a, b)
        a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
      end

      # 3x3 simetrik sistem çözümü (Gauss eleme)
      def solve(m, v)
        a = m.map(&:dup)
        b = v.dup
        3.times do |c|
          piv = (c..2).max_by { |r| a[r][c].abs }
          return nil if a[piv][c].abs < 1e-14
          a[c], a[piv] = a[piv], a[c]
          b[c], b[piv] = b[piv], b[c]
          ((c + 1)..2).each do |r|
            f = a[r][c] / a[c][c]
            (c..2).each { |k| a[r][k] -= f * a[c][k] }
            b[r] -= f * b[c]
          end
        end
        x = [0.0, 0.0, 0.0]
        2.downto(0) do |r|
          x[r] = (b[r] - ((r + 1)..2).sum { |k| a[r][k] * x[k] }) / a[r][r]
        end
        x
      end

      # Birbirinin aynısı (ya da çok yakın) normalleri tekilleştirir
      def unique_normals(ns)
        out = []
        ns.each { |n| out << n unless out.any? { |m| dot(m, n) > 0.999999 } }
        out
      end

      # p: köşe, ns: köşeye bağlı yüzlerin dışa bakan birim normalleri,
      # t: kalınlık (pozitif = içeri). Dönüş: ötelenmiş köşe.
      def offset_vertex(p, ns, t)
        ns = unique_normals(ns)
        return p if ns.empty?
        avg = ns.reduce([0.0, 0.0, 0.0]) { |s, n| [s[0] + n[0], s[1] + n[1], s[2] + n[2]] }
        l = Math.sqrt(dot(avg, avg))
        avg = l > 1e-12 ? avg.map { |x| x / l } : ns[0]
        guess = [p[0] - avg[0] * t, p[1] - avg[1] * t, p[2] - avg[2] * t]
        return [p[0] - ns[0][0] * t, p[1] - ns[0][1] * t, p[2] - ns[0][2] * t] if ns.length == 1
        # en küçük kareler: Σ (n·x - (n·p - t))² + λ|x - guess|²
        lam = 1e-10
        m = Array.new(3) { |i| Array.new(3) { |j| i == j ? lam : 0.0 } }
        v = guess.map { |g| g * lam }
        ns.each do |n|
          d = dot(n, p) - t
          3.times do |i|
            3.times { |j| m[i][j] += n[i] * n[j] }
            v[i] += n[i] * d
          end
        end
        solve(m, v) || guess
      end
    end
  end
end
