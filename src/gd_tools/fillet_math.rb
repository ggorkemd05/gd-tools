# encoding: UTF-8
# Fillet / Chamfer — saf geometri (SketchUp'a bağımsız, test edilebilir).
# Vektör ve noktalar [x, y, z] dizileri.

module GD
  module Tools
    module FilletMath
      module_function

      def add(a, b)
        [a[0] + b[0], a[1] + b[1], a[2] + b[2]]
      end
      def sub(a, b)
        [a[0] - b[0], a[1] - b[1], a[2] - b[2]]
      end
      def mul(a, k)
        [a[0] * k, a[1] * k, a[2] * k]
      end
      def dot(a, b)
        a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
      end
      def cross(a, b)
        [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]]
      end
      def len(a)
        Math.sqrt(dot(a, a))
      end
      def unit(a)
        (l = len(a)).zero? ? a : mul(a, 1.0 / l)
      end

      # Kenar kesitindeki profil.
      #  p      : kenar üzerindeki nokta
      #  n1, n2 : iki yüzeyin dışa bakan normalleri (birim)
      #  u1, u2 : her yüzeyin içine doğru, kenara dik birim yön
      #  mode   : :fillet | :chamfer,  size: yarıçap / pah mesafesi
      # Dönüş: { pts: [p, t1, (yay noktaları), t2], t1:, t2:, convex:, center: }
      def profile(p, n1, n2, u1, u2, mode, size, segs)
        convex = dot(u2, n1) < 0
        if mode == :chamfer
          t1 = add(p, mul(u1, size))
          t2 = add(p, mul(u2, size))
          return { pts: [p, t1, t2], t1: t1, t2: t2, convex: convex, center: nil }
        end
        s = convex ? 1.0 : -1.0
        k2 = dot(u2, n1)
        k1 = dot(u1, n2)
        return nil if k1.abs < 1e-9 || k2.abs < 1e-9
        # Merkez: iki yüzey düzlemine de "size" uzaklıkta (dışbükeyde malzemenin
        # içinde, içbükeyde boşlukta)
        a = -s * size / k1
        b = -s * size / k2
        c = add(p, add(mul(u1, a), mul(u2, b)))
        t1 = sub(c, mul(n1, dot(sub(c, p), n1)))
        t2 = sub(c, mul(n2, dot(sub(c, p), n2)))
        v1 = sub(t1, c)
        v2 = sub(t2, c)
        cosang = dot(unit(v1), unit(v2)).clamp(-1.0, 1.0)
        ang = Math.acos(cosang)
        arc = []
        if ang > 1e-6
          (1...segs).each do |i|
            t = i.to_f / segs
            w1 = Math.sin((1 - t) * ang) / Math.sin(ang)
            w2 = Math.sin(t * ang) / Math.sin(ang)
            arc << add(c, add(mul(v1, w1), mul(v2, w2)))
          end
        end
        { pts: [p, t1] + arc + [t2], t1: t1, t2: t2, convex: convex, center: c }
      end

      # Boolean'da çakışık yüzey kalmasın diye kesiciye tampon pay ekler.
      # Teğet noktaları (t1, t2) yerinde kalır; malzemenin dışına
      # (çıkarmada) ya da içine (eklemede) dik çıkıntılar eklenir. Böylece
      # yuvarlatma yüzeyin tam teğet çizgisinden başlar ve köşe küresiyle
      # birebir buluşur.
      def pad(prof, n1, n2, eps)
        sgn = prof[:convex] ? 1.0 : -1.0
        pts = prof[:pts]
        p0 = add(pts[0], mul(add(n1, n2), sgn * eps))
        a1 = add(pts[1], mul(n1, sgn * eps))
        a2 = add(pts[-1], mul(n2, sgn * eps))
        [p0, a1] + pts[1..-1] + [a2]
      end

      # 3x3 doğrusal sistem: satırları ns olan N için N x = rhs (Cramer)
      def solve3(ns, rhs)
        det = dot(ns[0], cross(ns[1], ns[2]))
        return nil if det.abs < 1e-9
        c12 = cross(ns[1], ns[2])
        c20 = cross(ns[2], ns[0])
        c01 = cross(ns[0], ns[1])
        add(add(mul(c12, rhs[0]), mul(c20, rhs[1])), mul(c01, rhs[2])).map { |v| v / det }
      end

      # Üç yüzeyin (dışa bakan normaller ns) buluştuğu P köşesi için
      # yuvarlatma küresi: merkez C (üç düzleme de r uzaklıkta, malzemenin
      # içinde) ve köşe kutusunun kenar vektörleri (n_j · v_i = -r δij).
      # Köşe kutusu eksi küre = köşeden ayrıca kesilecek parça.
      def corner(p, ns, r)
        c = solve3(ns, ns.map { |n| dot(n, p) - r })
        return nil unless c
        vs = (0..2).map { |i| solve3(ns, (0..2).map { |j| j == i ? -r : 0.0 }) }
        return nil if vs.any?(&:nil?)
        { p: p, c: c, vs: vs, r: r }
      end

      # Köşe kutusunun 8 köşesi; s: malzeme dışına taşma payı (oran)
      def corner_box(cr, s = 0.02)
        [-s, 1.0].product([-s, 1.0], [-s, 1.0]).map do |a, b, c|
          add(cr[:p], add(add(mul(cr[:vs][0], a), mul(cr[:vs][1], b)), mul(cr[:vs][2], c)))
        end
      end

      def dist_to_line(pt, c, d)
        len(cross(sub(pt, c), d))
      end
    end
  end
end
