# encoding: UTF-8
require 'sketchup.rb'
require 'json'

module GD
  module Tools
    # GitHub'dan otomatik güncelleme.
    # SketchUp açılınca depodaki version.json okunur; oradaki sürüm kurulu
    # sürümden yeniyse dist/GDTools.rbz indirilip kurulur. Yeni sürüm
    # SketchUp yeniden başlatılınca etkin olur.
    module Updater
      REPO   = 'ggorkemd05/gd-tools'.freeze
      BRANCH = 'main'.freeze
      RAW    = "https://raw.githubusercontent.com/#{REPO}/#{BRANCH}".freeze
      PREF   = 'GD_Tools_Updater'.freeze

      def self.newer?(remote, local)
        Gem::Version.new(remote.to_s) > Gem::Version.new(local.to_s)
      rescue StandardError
        false
      end

      # Önbelleğe takılmamak için adrese zaman damgası eklenir
      def self.fetch(path, &blk)
        url = "#{RAW}/#{path}?t=#{Time.now.to_i}"
        req = Sketchup::Http::Request.new(url, Sketchup::Http::GET)
        @reqs ||= []
        @reqs << req # yanıt gelene kadar silinmesin
        req.start do |r, res|
          @reqs.delete(r)
          blk.call(res)
        end
      rescue StandardError => e
        blk.call(nil, e)
      end

      # Sketchup::Http ikili dosyayı bozarsa yedek yol
      def self.fetch_binary_fallback(path)
        require 'net/http'
        require 'openssl'
        uri = URI("#{RAW}/#{path}?t=#{Time.now.to_i}")
        Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 15, read_timeout: 60) do |http|
          res = http.get(uri.request_uri)
          res.is_a?(Net::HTTPSuccess) ? res.body : nil
        end
      rescue StandardError
        nil
      end

      # version.json'u önce GitHub API'sinden (önbelleksiz) oku; olmazsa raw
      API = "https://api.github.com/repos/#{REPO}/contents/version.json?ref=#{BRANCH}".freeze

      def self.fetch_version(&blk)
        req = Sketchup::Http::Request.new("#{API}&t=#{Time.now.to_i}", Sketchup::Http::GET)
        req.headers = { 'Accept' => 'application/vnd.github.raw', 'User-Agent' => 'GD-Tools' }
        @reqs ||= []
        @reqs << req
        req.start do |r, res|
          @reqs.delete(r)
          ok = res && res.status_code == 200 && (JSON.parse(res.body)['version'] rescue nil)
          ok ? blk.call(res) : fetch('version.json', &blk)
        end
      rescue StandardError
        fetch('version.json', &blk)
      end

      def self.check(manual = false)
        return if @busy # bir kontrol / kurulum zaten sürüyor
        @busy = true
        fetch_version do |res, err|
          @busy = false
          if res.nil? || res.status_code != 200
            if manual
              msg = err ? err.message : "HTTP #{res && res.status_code}"
              GD::Tools.later { UI.messagebox("Güncelleme kontrol edilemedi (#{msg}).\nİnternet bağlantınızı kontrol edin.") }
            end
            next
          end
          info = (JSON.parse(res.body) rescue nil)
          next unless info && info['version']
          if newer?(info['version'], GD::Tools::VERSION)
            @busy = true
            install(info, manual)
          elsif manual
            GD::Tools.later { UI.messagebox("GD Tools güncel (sürüm #{GD::Tools::VERSION}).") }
          end
        end
      end

      def self.valid_rbz?(data, info)
        return false unless data && data.bytesize > 100
        return false unless data.byteslice(0, 2) == 'PK'
        info['size'].nil? || data.bytesize == info['size'].to_i
      end

      def self.install(info, manual)
        path = info['rbz'] || 'dist/GDTools.rbz'
        fetch(path) do |res, _err|
          @busy = false
          data = res && res.status_code == 200 ? res.body.to_s.dup.force_encoding('ASCII-8BIT') : nil
          data = fetch_binary_fallback(path) unless valid_rbz?(data, info)
          unless valid_rbz?(data, info)
            GD::Tools.later { UI.messagebox('GD Tools güncellemesi indirilemedi. Daha sonra tekrar denenecek.') } if manual
            next
          end
          file = File.join(Sketchup.temp_dir, "GDTools-#{info['version']}.rbz")
          File.binwrite(file, data)
          GD::Tools.later do
            begin
              prev = GD::Tools::VERSION
              mcp_was = (GD::Tools::MCP.running? rescue false)
              Sketchup.install_from_archive(file)
              now = reload! || info['version']
              # Güncelleme sırasında MCP sunucusu kapandıysa yeniden aç
              GD::Tools::MCP.start(false) if mcp_was && !(GD::Tools::MCP.running? rescue true)
              notes = info['notes'].to_s.strip
              if manual
                msg  = "GD Tools #{now} sürümüne güncellendi (önceki: #{prev}) ve etkinleştirildi.\n"
                msg += 'SketchUp\'ı yeniden başlatmana gerek yok.'
                msg += "\n\nYenilikler:\n#{notes}" unless notes.empty?
                UI.messagebox(msg)
              else
                notify("GD Tools #{now} sürümüne güncellendi ve etkinleştirildi. #{notes}".strip)
              end
            rescue Interrupt
              nil # kullanıcı kurulumu iptal etti
            rescue StandardError => e
              UI.messagebox("GD Tools güncellemesi kurulamadı:\n#{e.message}")
            end
          end
        end
      end

      # Eklenti dosyalarını SketchUp açıkken yeniden yükler: güncelleme
      # yeniden başlatmadan etkin olur. Menüye yeni eklenen seçenekler
      # (varsa) yine de bir sonraki açılışta görünür.
      FILES = %w[geo drape kat_core kat indir cleanup fillet_math fillet
                 bool_core bool shell_core shell thicken split sweep revolve loft_core loft xform_core xform mirror pattern
                 offset_face mesh_core print3d stretch updater mcp main].freeze

      def self.reload!
        dir = File.dirname(__FILE__)
        loader = File.join(File.dirname(dir), 'gd_tools.rb')
        ver = (File.read(loader, encoding: 'UTF-8')[/VERSION = '([\d.]+)'/, 1] rescue nil)
        old = $VERBOSE
        $VERBOSE = nil # sabitlerin yeniden tanımlanma uyarılarını gizle
        FILES.each do |f|
          path = File.join(dir, "#{f}.rb")
          load path if File.exist?(path)
        end
        if ver
          GD::Tools.send(:remove_const, :VERSION) if GD::Tools.const_defined?(:VERSION, false)
          GD::Tools.const_set(:VERSION, ver.freeze)
        end
        ver
      ensure
        $VERBOSE = old
      end

      # Ekranı bölmeyen bildirim (köşede); olmazsa durum çubuğu
      def self.notify(msg)
        ext = Sketchup.extensions['GD Tools']
        if ext && defined?(UI::Notification)
          UI::Notification.new(ext, msg).show
        else
          Sketchup.status_text = msg
        end
      rescue StandardError
        Sketchup.status_text = msg
      end

      def self.auto?
        Sketchup.read_default(PREF, 'auto', true)
      end

      def self.toggle_auto
        Sketchup.write_default(PREF, 'auto', !auto?)
      end
    end
  end
end
