# encoding: UTF-8
require 'sketchup.rb'
require 'json'

module GD
  module Tools
    # Mirror ve Pattern için ortak yardımcılar.
    module Xform
      XC = GD::Tools::XformCore

      def self.a(p)
        [p.x.to_f, p.y.to_f, p.z.to_f]
      end

      def self.tr(arr)
        Geom::Transformation.new(arr)
      end

      def self.inst?(e)
        e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
      end

      # Yalnızca aynı düzlemdeki yüzlerden oluşan grup / bileşen -> [nokta, normal]
      def self.flat_plane(inst)
        faces = inst.definition.entities.grep(Sketchup::Face)
        return nil if faces.empty?
        pl = faces[0].plane
        return nil unless faces.all? { |f| f.vertices.all? { |v| v.position.distance_to_plane(pl).to_f < 0.001 } }
        t = inst.transformation
        n = faces[0].normal.transform(t)
        n.normalize!
        [faces[0].vertices[0].position.transform(t), n]
      end

      # Seçimi ayır:
      #  objs  : dönüştürülecek grup / bileşenler
      #  loose : dönüştürülecek gruplanmamış geometri
      #  plane : ayna düzlemi olarak kullanılacak düz grup ya da tek başına duran düz yüz(ler)
      #  axis  : tek başına duran tek çizgi ya da kılavuz çizgi (yön / eksen)
      def self.split_selection(sel, want_plane)
        objs = sel.select { |e| inst?(e) }
        geo = sel.select { |e| e.is_a?(Sketchup::Face) || e.is_a?(Sketchup::Edge) }
        axis = sel.grep(Sketchup::ConstructionLine).first
        plane = nil

        # Tek başına duran tek çizgi -> eksen
        lone = geo.grep(Sketchup::Edge).select { |e| e.faces.empty? && e.all_connected.length == 1 }
        if axis.nil? && lone.length == 1 && (geo.length > 1 || !objs.empty?)
          axis = lone[0]
          geo -= lone
        end

        if want_plane
          flats = objs.select { |o| flat_plane(o) }
          if flats.length == 1 && objs.length > 1
            plane = flat_plane(flats[0])
            plane << flats[0]
            objs -= flats
          elsif !objs.empty? && !geo.empty? && geo.all? { |e| e.is_a?(Sketchup::Face) || e.faces.any? { |f| geo.include?(f) } }
            faces = geo.grep(Sketchup::Face)
            pl = faces[0].plane
            if faces.all? { |f| f.vertices.all? { |v| v.position.distance_to_plane(pl).to_f < 0.001 } }
              plane = [faces[0].vertices[0].position, faces[0].normal, *geo]
              geo = []
            end
          end
        end
        { objs: objs, loose: geo, plane: plane, axis: axis }
      end

      def self.axis_line(ax)
        if ax.is_a?(Sketchup::ConstructionLine)
          [ax.position, ax.direction.normalize]
        else
          [ax.start.position, (ax.end.position - ax.start.position).normalize]
        end
      end

      def self.bounds(items)
        b = Geom::BoundingBox.new
        items.each { |e| b.add(e.bounds) }
        b
      end

      # Grubu patlat; yansıma (negatif determinant) sonrası ters dönen yüzleri düzelt
      def self.explode_keep_normals(g)
        t = g.transformation
        want = {}
        g.entities.grep(Sketchup::Face).each do |f|
          c = f.bounds.center.transform(t)
          n = f.normal.transform(t)
          next unless n.valid?
          want[a(c).map { |x| (x * 100).round }] = n.normalize
        end
        out = g.explode
        Array(out).grep(Sketchup::Face).each do |f|
          next unless f.valid?
          n = want[a(f.bounds.center).map { |x| (x * 100).round }]
          f.reverse! if n && f.normal.dot(n) < 0
        end
        out
      end

      # Nesneleri / gruplanmamış geometriyi verilen dönüşümlerle kopyala (ya da
      # copy=false ise tek dönüşümle taşı). Gruplanmamış geometri bir kez
      # geçici gruba alınır, kopyaları patlatılarak çevre geometriyle birleşir.
      # Dönüş: oluşan yeni nesneler / varlıklar
      def self.place_many(ents, objs, loose, arrs, copy, merge_loose = true)
        made = []
        tmp = loose.empty? ? nil : ents.add_group(loose)
        arrs.each do |arr|
          t = tr(arr)
          objs.each do |o|
            if copy
              if o.is_a?(Sketchup::Group)
                c = o.copy
                c.transform!(t)
              else
                c = ents.add_instance(o.definition, t * o.transformation)
                c.material = o.material
                c.layer = o.layer
                c.name = o.name
              end
              made << c
            else
              o.transform!(t)
              made << o
            end
          end
          next unless tmp
          c = copy ? tmp.copy : tmp
          c.transform!(t)
          if merge_loose
            made.concat(Array(explode_keep_normals(c)))
          else
            made << c
          end
        end
        tmp.explode if tmp && copy && tmp.valid?
        made
      end
    end
  end
end
