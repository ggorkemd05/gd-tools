# encoding: UTF-8
# Mirror / Pattern — SketchUp'tan bağımsız dönüşüm matematiği.
# Matrisler SketchUp'ın Geom::Transformation.new(dizi) beklediği 16 elemanlı
# sütun sıralı (column-major) dizilerdir.

module GD
  module Tools
    module XformCore
      module_function

      def norm(v)
        l = Math.sqrt(v[0]**2 + v[1]**2 + v[2]**2)
        raise ArgumentError, 'sıfır vektör' if l < 1e-12
        v.map { |x| x / l }
      end

      def dot(a, b)
        a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
      end

      # 3x3 (satır sıralı) + öteleme -> sütun sıralı 16'lık dizi
      def pack(m, t)
        [m[0][0], m[1][0], m[2][0], 0.0,
         m[0][1], m[1][1], m[2][1], 0.0,
         m[0][2], m[1][2], m[2][2], 0.0,
         t[0], t[1], t[2], 1.0]
      end

      def apply(arr, p)
        [arr[0] * p[0] + arr[4] * p[1] + arr[8] * p[2] + arr[12],
         arr[1] * p[0] + arr[5] * p[1] + arr[9] * p[2] + arr[13],
         arr[2] * p[0] + arr[6] * p[1] + arr[10] * p[2] + arr[14]]
      end

      # p noktasından geçen, n normalli düzleme göre yansıma
      def reflection(p, n)
        n = norm(n)
        m = (0..2).map { |i| (0..2).map { |j| (i == j ? 1.0 : 0.0) - 2.0 * n[i] * n[j] } }
        d = dot(p, n)
        pack(m, n.map { |x| 2.0 * d * x })
      end

      # Rodrigues: c merkezli, u eksenli, a radyan dönüş
      def rotation(c, u, a)
        u = norm(u)
        x, y, z = u
        co = Math.cos(a)
        si = Math.sin(a)
        t = 1 - co
        m = [[t * x * x + co,     t * x * y - si * z, t * x * z + si * y],
             [t * x * y + si * z, t * y * y + co,     t * y * z - si * x],
             [t * x * z - si * y, t * y * z + si * x, t * z * z + co]]
        mc = (0..2).map { |i| m[i][0] * c[0] + m[i][1] * c[1] + m[i][2] * c[2] }
        pack(m, (0..2).map { |i| c[i] - mc[i] })
      end

      def translation(v)
        pack([[1.0, 0.0, 0.0], [0.0, 1.0, 0.0], [0.0, 0.0, 1.0]], v)
      end

      # Doğrusal dizi: count kopya (orijinal dahil), dir yönünde spacing arayla.
      # Dönüş: orijinal hariç kopyaların dönüşümleri
      def linear(dir, spacing, count)
        d = norm(dir)
        (1...count).map { |i| translation(d.map { |x| x * spacing * i }) }
      end

      # Noktaların u yönündeki boyu (en uzak iki izdüşüm arası)
      def extent(points, u)
        u = norm(u)
        d = points.map { |p| dot(p, u) }
        d.max - d.min
      end

      # Dairesel dizi: count kopya (orijinal dahil), toplam açı (derece).
      # 360'ta son kopya ilkine binmesin diye aralık açı/count; değilse açı/(count-1)
      def circular(c, u, total_deg, count)
        full = (total_deg - 360.0).abs < 1e-9
        step = total_deg * Math::PI / 180.0 / (full ? count : [count - 1, 1].max)
        (1...count).map { |i| rotation(c, u, step * i) }
      end
    end
  end
end
