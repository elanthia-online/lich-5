# frozen_string_literal: true

require 'net/http'
require 'optparse'
require_relative '../../lib/r4l5_contract_check'

module Lich
  # Small bounded HTTPS reader: no package installation, redirects to HTTP,
  # credentials, or recovery side effects. Local paths support offline checks.
  module ContractDocument
    LIMIT = 5 * 1024 * 1024
    # Seconds to wait before the second and third attempts at a document whose
    # server failed (HTTP 5xx) or whose connection timed out, was reset or was
    # refused (TRANSIENT_ERRORS). A peer that closes without replying raises
    # EOFError or an SSL error, and is not retried. A 5xx from the contract
    # host failed CI three times in a fortnight; a lasting outage still fails,
    # with the same message.
    RETRY_DELAYS = [2, 5].freeze
    TRANSIENT_ERRORS = [Net::OpenTimeout, Net::ReadTimeout, Errno::ECONNRESET, Errno::ECONNREFUSED].freeze

    # Raised for a server error (HTTP 5xx), which a later attempt may not see.
    class ServerError < RuntimeGemContract::Error; end

    def self.read(location, redirects: 5)
      return File.binread(location, LIMIT + 1).tap { |bytes| check_size!(bytes) } unless location.start_with?('https://')
      uri = checked_uri(location)
      attempts = 0
      begin
        attempts += 1
        fetch(uri, redirects)
      rescue ServerError, *TRANSIENT_ERRORS
        delay = RETRY_DELAYS[attempts - 1]
        raise unless delay

        sleep delay
        retry
      end
    end

    # Parses an HTTPS URL without credentials, or refuses it.
    def self.checked_uri(location)
      uri = URI(location)
      raise RuntimeGemContract::Error, 'contract URL must use HTTPS without credentials' unless uri.scheme == 'https' && uri.host && !uri.userinfo

      uri
    end

    # One attempt at an HTTPS document, following redirects within it, so a
    # retry starts again from the first URL.
    def self.fetch(uri, redirects)
      bytes = +''
      result = nil
      Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 15, read_timeout: 30, write_timeout: 30) do |http|
        http.request(Net::HTTP::Get.new(uri)) do |response|
          case response
          when Net::HTTPSuccess
            response.read_body { |chunk| bytes << chunk; check_size!(bytes) }
            result = bytes
          when Net::HTTPRedirection
            raise RuntimeGemContract::Error, 'too many contract redirects' if redirects.zero?
            destination = URI.join(uri, response.fetch('location')).to_s
            raise RuntimeGemContract::Error, 'contract redirect must use HTTPS' unless destination.start_with?('https://')
            result = fetch(checked_uri(destination), redirects - 1)
          when Net::HTTPServerError
            raise ServerError, "contract acquisition failed: HTTP #{response.code}"
          else raise RuntimeGemContract::Error, "contract acquisition failed: HTTP #{response.code}"
          end
        end
      end
      result
    end

    # Decode JSON text separately from the raw bytes used for integrity checks.
    def self.read_json(location)
      bytes = read(location)
      JSON.parse(bytes.b.delete_prefix([239, 187, 191].pack('C*')).force_encoding(Encoding::UTF_8))
    end

    # Offline callers can supply a version explicitly. Release workflows use
    # the prepared candidate's own version; no next-release version is guessed.
    def self.version_for(manifest_bytes, gemfile, explicit: nil)
      document = JSON.parse(manifest_bytes)
      targets = document.is_a?(Hash) ? document['targets'] : nil
      ranged = targets.is_a?(Array) && targets.any? do |target|
        target.is_a?(Hash) && target['platform'] == RuntimeGemContract::PLATFORM && target['ruby_abi'] == '4.0' &&
          target['units'].is_a?(Array) && target['units'].any? { |unit| unit.is_a?(Hash) && unit.key?('lich_versions') }
      end
      return nil unless explicit || ranged
      version = explicit
      unless version
        path = File.join(File.dirname(gemfile), 'lib/version.rb')
        raise RuntimeGemContract::Error, 'ranged checks require --lich-version or candidate lib/version.rb' unless File.file?(path)
        version = File.binread(path)[/^LICH_VERSION = '([^']+)'/, 1]
      end
      raise RuntimeGemContract::Error, 'invalid candidate Lich version' unless version.is_a?(String) && !version.empty? && Gem::Version.correct?(version)
      version
    end

    def self.check_size!(bytes)
      raise RuntimeGemContract::Error, 'contract document exceeds size limit' if bytes.bytesize > LIMIT
    end
  end
end

if $PROGRAM_NAME == __FILE__
  base = 'https://github.com/elanthia-online/Ruby4Lich5/releases'
  options = {
    gemfile: File.expand_path('../../Gemfile', __dir__),
    lockfile: File.expand_path('../../Gemfile.lock', __dir__),
    manifest: "#{base}/download/R4L5-gem-bundle-x64-mingw-ucrt/R4L5-gem-manifest.json",
    provenance: "#{base}/latest/download/installer-provenance.json"
  }
  parser = OptionParser.new do |opts|
    opts.banner = 'Usage: ruby .github/scripts/check_r4l5_contract.rb [options]'
    %i[gemfile lockfile manifest provenance candidate_sha installer lich_version].each do |key|
      opts.on("--#{key.to_s.tr('_', '-')} VALUE") { |value| options[key] = value }
    end
  end
  begin
    parser.parse!
    raise Lich::RuntimeGemContract::Error, 'unexpected arguments' unless ARGV.empty?
    if options[:candidate_sha] && !Lich::RuntimeGemContract::COMMIT.match?(options[:candidate_sha])
      raise Lich::RuntimeGemContract::Error, '--candidate-sha requires a full commit SHA'
    end
    manifest_bytes = Lich::ContractDocument.read(options[:manifest])
    version = Lich::ContractDocument.version_for(manifest_bytes, options[:gemfile], explicit: options[:lich_version])
    result = Lich::R4L5ContractCheck.verify!(
      gemfile: File.binread(options[:gemfile]), lockfile: File.binread(options[:lockfile]),
      manifest_bytes: manifest_bytes,
      provenance: Lich::ContractDocument.read_json(options[:provenance]),
      candidate_sha: options[:candidate_sha], installer_path: options[:installer], lich_version: version
    )
    puts "R4L5 contract accepted: #{result.fetch('packages').length} locked Windows packages; matching installer predecessor"
    result.fetch('bundled').each do |name, versions|
      puts "RubyInstaller supplies #{name}: lock=#{versions['locked'] || 'unlisted'}, supplied=#{versions['supplied']}" if versions['locked'] != versions['supplied']
    end
  rescue Lich::RuntimeGemContract::Error, OptionParser::ParseError, JSON::ParserError, IOError, SystemCallError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError => e
    warn "R4L5 contract rejected: #{e.message}"
    exit 1
  end
end
