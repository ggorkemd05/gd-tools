# encoding: UTF-8
require 'sketchup.rb'
require 'extensions.rb'

module GD
  module Tools
    VERSION = '2.11.0'.freeze unless defined?(VERSION)

    unless file_loaded?(__FILE__)
      ext = SketchupExtension.new('GD Tools', 'gd_tools/main')
      ext.description = 'GD Tools: çizgilerden yüzey oluşturma (AutoCAD importları), temizlik (iç/üst üste yüzeyler, ' \
                        'gereksiz ve boşta çizgiler), Fillet / Chamfer, katı gerektirmeyen Boolean (çıkar / birleştir / kesişim), araziye giydirme, DXF kat sayısına göre ' \
                        'bina yükseltme, binaları araziye indirme ve Claude için MCP sunucusu. GitHub üzerinden kendini günceller.'
      ext.version     = VERSION
      ext.creator     = 'GD'
      ext.copyright   = '2026'
      Sketchup.register_extension(ext, true)
      file_loaded(__FILE__)
    end
  end
end
