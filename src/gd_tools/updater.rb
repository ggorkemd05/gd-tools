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

      def self.check(manual = false)
        fetch('version.json') do |res, err|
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
              Sketchup.install_from_archive(file)
              notes = info['notes'].to_s.strip
              msg  = "GD Tools #{info['version']} sürümüne güncellendi (önceki: #{GD::Tools::VERSION}).\n"
              msg += "Yeni sürüm SketchUp'ı yeniden başlatınca etkin olur."
              msg += "\n\nYenilikler:\n#{notes}" unless notes.empty?
              UI.messagebox(msg)
            rescue Interrupt
              nil # kullanıcı kurulumu iptal etti
            rescue StandardError => e
              UI.messagebox("GD Tools güncellemesi kurulamadı:\n#{e.message}")
            end
          end
        end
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
