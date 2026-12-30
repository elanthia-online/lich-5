# lib/dependency_recovery.rb
require 'digest'
require 'fileutils'
require 'json'
require 'net/http'
require 'open-uri'
require 'openssl'
require 'rbconfig'
require 'rubygems/installer'
require 'securerandom'
require 'stringio'
require 'tempfile'
require 'time'
require 'timeout'
require 'tmpdir'
require 'uri'
require 'zlib'
require_relative 'recovery_unit_policy'
require_relative 'runtime_gem_contract'

module Lich
  # Restores approved runtime gems from the Ruby4Lich5 manifest when an
  # installed runtime is incomplete or a native extension cannot load. The
  # manifest is deliberately an allow-list: a gem name is never turned into a
  # URL, shell command, or RubyGems request by this class.
  #
  # A manifest is a release asset controlled by the same human-reviewed
  # promotion as the gem bundle. Its SHA-256 values protect against accidental
  # corruption and mismatched assets; they are not a substitute for signing,
  # because the manifest and assets currently share a publisher.
  class DependencyRecovery
    # Ruby4Lich5 publishes one manifest per Windows platform, under the
    # release tag R4L5-gem-bundle-<platform>.
    MANIFEST_URL_FORMAT = 'https://github.com/elanthia-online/Ruby4Lich5/releases/download/' \
                          'R4L5-gem-bundle-%s/R4L5-gem-manifest.json'
    DEFAULT_MANIFEST_URL = format(MANIFEST_URL_FORMAT, RuntimeGemContract::PLATFORM)
    LOCK_FILENAME = '.lich-dependency-recovery.lock'
    HTTP_OPEN_TIMEOUT_SECONDS = 10
    HTTP_READ_TIMEOUT_SECONDS = 60
    MANIFEST_TIMEOUT_SECONDS = 30
    DOWNLOAD_TIMEOUT_SECONDS = 300
    MAX_MANIFEST_BYTES = 5 * 1024 * 1024
    # One retry gets a newly signed release-asset redirect, which clears a
    # one-off CDN failure such as "618 jwt:expired".
    MANIFEST_FETCH_ATTEMPTS = 2
    MANIFEST_RETRY_DELAY_SECONDS = 1
    # Last manifest a startup accepted, kept beside Lich's data (see
    # GemCheck.manifest_cache_path and #save_accepted_manifest).
    MANIFEST_CACHE_FILENAME = 'r4l5-gem-manifest.cache.json'
    NATIVE_LOAD_TIMEOUT_SECONDS = 60
    PARENT_EXIT_TIMEOUT_SECONDS = 120
    SHA256_PATTERN = /\Asha256:[0-9a-f]{64}\z/
    SAFE_FILENAME = /\A(?!\.+\z)[^\\\/]+\z/
    SAFE_NAME = /\A[a-zA-Z0-9_.-]+\z/

    # Result of a successful or unsuccessful recovery attempt.
    Result = Struct.new(:installed_gems, :error, :restart_required, :error_kind, keyword_init: true) do
      # @return [Boolean] whether recovery completed successfully
      def success?
        error.nil?
      end
    end

    # A validated, manifest-derived set of units. Planning intentionally
    # fetches no gem artifacts, so callers can obtain user consent before an
    # installation changes the runtime.
    # +source+ is :live for a freshly fetched manifest, whose raw
    # +manifest_bytes+ #save_accepted_manifest can save once startup accepts
    # it, or :cached when the fetch failed and the saved copy was used;
    # +fetched_at+ is when that copy was fetched and +acquisition_error+ is
    # why this fetch failed.
    Plan = Struct.new(:units, :error, :target, :error_kind, :source, :fetched_at, :acquisition_error, :manifest_bytes,
                      keyword_init: true) do
      # @return [Boolean] whether the requested units are approved and valid
      def success?
        error.nil?
      end

      # @return [Boolean] whether this plan came from the cached manifest
      def cached?
        source == :cached
      end
    end

    # Raised internally for malformed manifests and rejected artifacts.
    class Error < StandardError; end
    class StagingTimeoutError < Error; end
    # Raised before any gem is installed or scheduled when a directory
    # RubyGems must write to in the gem home is read-only or denies writes.
    class GemHomeNotWritableError < Error; end
    # Raised when a well-formed manifest publishes no target for the running
    # Ruby ABI and platform (for example native ARM64 Windows Ruby while only
    # x64 is published). This is a coverage gap, not a corrupt manifest.
    class UnsupportedRuntimeError < Error; end

    # A response body that ended early: shorter than its Content-Length, or
    # empty. Net::HTTP returns such a body without raising.
    class IncompleteTransferError < IOError; end

    # A manifest response in a Content-Encoding #fetch cannot decode. The
    # request asks for identity, so this is the server's doing, not the
    # policy's: like a failed transfer, it says nothing about the manifest.
    class UnsupportedEncodingError < IOError; end

    # Network and transfer failures: the policy could not be fetched, which
    # says nothing about whether it, or the installed gems, are valid. Zlib
    # errors come from a damaged or cut-short compressed body.
    ACQUISITION_ERRORS = [OpenURI::HTTPError, SocketError, SystemCallError, IOError, Timeout::Error, OpenSSL::SSL::SSLError,
                          Net::ProtocolError, Net::HTTPBadResponse, Zlib::Error].freeze

    # Gem home subdirectories Gem::Installer#install writes into for a gem
    # without executables (see #verify_gem_home_writable!).
    GEM_HOME_WRITE_DIRS = %w[gems specifications extensions cache build_info].freeze

    # kernel32 calls the replacement helper uses to wait for Lich to exit.
    #
    # Ruby's Process.kill(0, pid) on Windows only checks that OpenProcess
    # succeeds. An exited process stays openable while any other process
    # still holds a handle to it, so polling kill(0) can report a finished
    # Lich as running until the helper gives up. Waiting on the process
    # handle reports the exit itself. Fiddle and kernel32 load on first use,
    # so other platforms never touch them.
    module WindowsProcessApi
      SYNCHRONIZE = 0x0010_0000
      PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
      ERROR_INVALID_PARAMETER = 87
      WAIT_OBJECT_0 = 0
      WAIT_TIMEOUT = 0x102

      module_function

      # Opens a handle that can wait on +pid+.
      # @param pid [Integer]
      # @return [Array(Fiddle::Pointer, nil), Array(nil, Integer)] the handle,
      #   or nil and the Win32 error code when OpenProcess fails
      def open(pid)
        handle = kernel32.OpenProcess(SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION, 0, pid)
        error = Fiddle.win32_last_error
        handle.null? ? [nil, error] : [handle, nil]
      end

      # @param handle [Fiddle::Pointer] handle from {open}
      # @param milliseconds [Integer]
      # @return [Array(Integer, Integer)] WaitForSingleObject result and Win32 error
      def wait(handle, milliseconds)
        result = kernel32.WaitForSingleObject(handle, milliseconds)
        [result, Fiddle.win32_last_error]
      end

      # @param handle [Fiddle::Pointer] handle from {open}
      # @return [void]
      def close(handle)
        kernel32.CloseHandle(handle)
      end

      # @return [Module] Fiddle bindings for the kernel32 functions above
      def kernel32
        @kernel32 ||= begin
          require 'fiddle/import'
          Module.new do
            extend Fiddle::Importer
            dlload 'kernel32.dll'
            extern 'void* OpenProcess(unsigned long, int, unsigned long)'
            extern 'unsigned long WaitForSingleObject(void*, unsigned long)'
            extern 'int CloseHandle(void*)'
          end
        end
      end
    end

    # The manifest this runtime reads unless LICH_GEM_MANIFEST_URL is set:
    # its own platform's when Ruby4Lich5 publishes one
    # (RuntimeGemContract::PLATFORMS), otherwise the x64 one. A runtime without
    # its own manifest (x86, a Ruby Ruby4Lich5 does not target) therefore
    # still reads a real manifest, finds no target for itself and takes the
    # unsupported-runtime fallback instead of failing on a missing URL. The
    # list of published platforms lives only in RuntimeGemContract.
    # @param platform [Gem::Platform, String] the running Ruby's platform
    # @return [String] HTTPS manifest location
    def self.default_manifest_url(platform = Gem::Platform.local)
      format(MANIFEST_URL_FORMAT, RuntimeGemContract.runtime_platform(platform))
    end

    # @param manifest_url [String] HTTPS manifest location; LICH_GEM_MANIFEST_URL
    #   when set, else this platform's (#default_manifest_url)
    # @param gem_home [String] runtime-owned installation directory
    # @param temp_dir [String] Lich-owned directory for transient recovery files
    # @param http_get [#call, nil] test seam returning binary response content
    # @param install_gem [#call, nil] test seam for local gem installation
    # @param extract_zip [#call, nil] test seam for zip extraction
    # @param windows_process_api [#open, #wait, #close] test seam for the
    #   kernel32 calls that wait for Lich to exit
    # @param relaunch [Array<String>, Boolean] what a deferred replacement
    #   relaunches Lich with: an Array is the exact argument list, which
    #   GemCheck passes for a session with its secret arguments already
    #   removed (GemCheck.relaunch_arguments); true is this process's ARGV
    #   as it is, for a direct caller such as Ruby4Lich5's recovery probe;
    #   false relaunches nothing, which GemCheck passes for a one-shot command
    #   (see GemCheck.relaunch_after_repair?)
    # @param manifest_cache_path [String, nil] where #policy_plan reads the
    #   saved manifest during an outage and #save_accepted_manifest writes it;
    #   nil (the default) disables both, so every plan uses a live fetch. Only
    #   GemCheck's startup check passes a path.
    # @param sleeper [#call] called with the retry pause in seconds (Numeric)
    #   before the second manifest fetch; a test seam
    def initialize(manifest_url: ENV.fetch('LICH_GEM_MANIFEST_URL') { self.class.default_manifest_url },
                   gem_home: Gem.dir, temp_dir: (defined?(TEMP_DIR) ? TEMP_DIR : Dir.tmpdir),
                   http_get: nil, install_gem: nil, extract_zip: nil,
                   helper_launcher: nil, lich_version: (defined?(LICH_VERSION) ? LICH_VERSION : nil),
                   windows_process_api: WindowsProcessApi, relaunch: true, manifest_cache_path: nil,
                   sleeper: ->(seconds) { sleep(seconds) })
      @windows_process_api = windows_process_api
      @manifest_cache_path = manifest_cache_path
      @sleeper = sleeper
      @relaunch = relaunch
      @lich_version = lich_version
      @manifest_url = manifest_url
      @gem_home = gem_home
      @temp_dir = temp_dir
      @http_get = http_get
      @install_gem = install_gem || method(:install_gem_file)
      @extract_zip = extract_zip || method(:extract_zip_file)
      @helper_launcher = helper_launcher || method(:launch_windows_helper)
    end

    # Loads and validates the manifest units covering +gem_names+, without
    # downloading gem artifacts. Callers use this to request consent first.
    #
    # @param gem_names [Array<String>] approved gem names to restore
    # @return [Plan]
    def recovery_plan(gem_names)
      requested = Array(gem_names).map(&:to_s).reject(&:empty?).uniq
      return Plan.new(units: []) if requested.empty?

      Plan.new(units: units_for(load_manifest, requested))
    rescue Error, JSON::ParserError, OpenURI::HTTPError, SocketError, SystemCallError => e
      Plan.new(units: [], error: e.message)
    rescue StandardError => e
      Plan.new(units: [], error: "#{e.class}: #{e.message}")
    end

    # The complete applicable target is checked before choosing required roots.
    # RubyInstaller-provided roots need no artifact, and are checked separately.
    #
    # With a +manifest_cache_path+, when the fetch fails for network reasons
    # only, the plan is built from the saved copy instead (Plan#cached?), with
    # the same validation. A missing, corrupt or mismatched copy (another
    # manifest URL or Lich version) leaves the acquisition error. Invalid
    # policy never falls back. Nothing is saved here: the caller saves a live
    # plan's manifest with #save_accepted_manifest once startup accepts it.
    #
    # @param gem_names [Array<String>] required startup gem names
    # @return [Plan]
    def policy_plan(gem_names)
      manifest, bytes = fetch_manifest_document
      plan = plan_for(manifest, gem_names)
      plan.manifest_bytes = bytes
      plan
    rescue *ACQUISITION_ERRORS => e
      acquisition_error = "#{e.class}: #{e.message}"
      cached_policy_plan(gem_names, acquisition_error) || Plan.new(units: [], error: acquisition_error, error_kind: :acquisition)
    rescue UnsupportedRuntimeError => e
      Plan.new(units: [], error: "#{e.class}: #{e.message}", error_kind: :unsupported_runtime)
    rescue StandardError => e
      Plan.new(units: [], error: "#{e.class}: #{e.message}", error_kind: :invalid)
    end

    # Saves the manifest behind a live +plan+ as the copy a later outage
    # uses. Call it only after startup accepted the plan (the policy check
    # passed and the selected gems activated), so a manifest startup rejects
    # never replaces a working copy. Does nothing without a cache path, for
    # a cached plan, or when the write fails.
    #
    # @param plan [Plan] a plan returned by #policy_plan
    # @return [void]
    def save_accepted_manifest(plan)
      return unless plan.respond_to?(:source) && plan.source == :live && plan.manifest_bytes

      write_manifest_cache(plan.manifest_bytes)
    end

    # Downloads, verifies, and installs a previously approved manifest plan.
    # Installation always targets +Gem.dir+ (or the injected runtime directory),
    # never a user-controlled GEM_HOME.
    #
    # @param gem_names [Array<String>] approved gem names to restore
    # @param force [Boolean] reinstall even when the manifest version is present
    # @param plan [Plan, nil] plan obtained before user consent
    # @param restart [Boolean] defer all replacements until this process exits
    # @param preserve_newer [Boolean] retain installed versions above the policy floor
    # @return [Result]
    def recover(gem_names, force: false, plan: nil, restart: false, preserve_newer: false)
      planned = plan || recovery_plan(gem_names)
      return Result.new(installed_gems: [], error: planned.error) unless planned.success?

      result = with_recovery_workspace do |work_dir|
        artifact_cache = {}
        # No runtime lock or Gem.dir write occurs until every requested unit is
        # downloaded, extracted, and hash-verified. An unreachable release
        # endpoint therefore fails closed without changing the runtime.
        staged_units = Timeout.timeout(DOWNLOAD_TIMEOUT_SECONDS, StagingTimeoutError) { planned.units.map { |unit| stage_unit(unit, work_dir, artifact_cache) } }
        with_install_lock do
          # Fail here, while Lich is still running and nothing has changed,
          # rather than in the detached helper after Lich has exited, where
          # the player only sees a popup and the next start asks again.
          replace_after_exit = restart || staged_units.any? { |staged| native_runtime_unit?(staged.fetch(:unit)) }
          # The helper moves installed versions aside first, except newer
          # ones under preserve_newer; an in-process install leaves them.
          verify_gem_home_writable!(staged_units, keeps_installed_newer: !replace_after_exit || preserve_newer)
          if replace_after_exit
            schedule_runtime_replacement(staged_units, work_dir, preserve_newer: preserve_newer)
            Result.new(installed_gems: [], restart_required: true)
          else
            installed = staged_units.flat_map { |staged| install_staged_unit(staged, force: force) }
            Result.new(installed_gems: installed)
          end
        end
      end
      refresh_rubygems! unless result.restart_required
      result
    rescue StagingTimeoutError => e
      Result.new(installed_gems: [], error: "Recovery staging timed out: #{e.message}", error_kind: :timeout)
    rescue GemHomeNotWritableError => e
      Result.new(installed_gems: [], error: e.message, error_kind: :gem_home_not_writable)
    rescue Error, JSON::ParserError, OpenURI::HTTPError, SocketError, SystemCallError => e
      Result.new(installed_gems: [], error: e.message)
    rescue StandardError => e
      # Recovery runs during boot. Keep an unexpected implementation failure
      # from turning into an unhelpful backtrace before GemCheck can report it.
      Result.new(installed_gems: [], error: "#{e.class}: #{e.message}")
    end

    # Runs in a detached Ruby process after the original Lich process exits.
    # The payload contains only already-hash-verified package paths and, for
    # a session, the original Lich invocation to relaunch (nil for a one-shot
    # command); artifacts are re-verified before replacement.
    #
    # @param payload_path [String] JSON transaction description
    # @return [Boolean] whether the replacement (and relaunch, if any) succeeded
    def self.run_windows_replacement(payload_path)
      payload = JSON.parse(File.read(payload_path))
      recovery = new(gem_home: payload.fetch('gem_home'), temp_dir: payload.fetch('temp_dir'))
      recovery.send(:run_windows_replacement!, payload)
      true
    rescue StandardError => e
      log_helper_failure(payload_path, e)
      false
    end

    # @param payload_path [String]
    # @param error [Exception]
    # @return [void]
    def self.log_helper_failure(payload_path, error)
      payload = JSON.parse(File.read(payload_path)) rescue {}
      log_path = File.join(payload.fetch('temp_dir', Dir.tmpdir), 'lich5-missing-gems.log')
      File.open(log_path, 'a') do |file|
        file.puts "[#{Time.now}] Lich5 native gem replacement failure"
        # Indent every line, so a message line starting with "[" is not read
        # as the start of a new entry when the log is trimmed.
        "#{error.class}: #{error.message}".each_line { |line| file.puts "  #{line.chomp}" }
        file.puts
        file.puts '  Diagnostics:'
        file.puts "    Lich:            #{payload.fetch('lich_version', nil) || 'unknown'}"
        file.puts "    Ruby:            #{RUBY_DESCRIPTION}"
        file.puts "    Ruby path:       #{RbConfig.ruby}"
        file.puts "    Gem home:        #{payload.fetch('gem_home', Gem.dir)}"
        file.puts "    Working dir:     #{payload.dig('restart', 'chdir') || Dir.pwd}"
        file.puts
      end
      return unless Gem.win_platform?

      require 'win32ole'
      WIN32OLE.new('WScript.Shell').Popup(
        "Lich could not update the Ruby gem runtime. See #{log_path} for details.",
        0, 'Lich5: Ruby Gem Recovery', 16
      )
    rescue StandardError
      nil
    end

    private

    # @return [Hash] validated manifest document
    def load_manifest
      fetch_manifest_document.first
    end

    # Fetches (with one retry) and parses the manifest within one time budget.
    #
    # @return [Array(Hash, String)] the validated document and its raw bytes
    # @api private
    def fetch_manifest_document
      Timeout.timeout(MANIFEST_TIMEOUT_SECONDS) do
        bytes = fetch_with_retry(@manifest_url)
        [validate_manifest_document!(JSON.parse(bytes)), bytes]
      end
    end

    # Checks the top-level manifest shape: a schema 1 object with a targets
    # array. Targets and units are checked later by #plan_for.
    #
    # @param document [Object] parsed manifest JSON
    # @return [Hash] +document+
    # @raise [Error] when the shape or schema is wrong
    # @api private
    def validate_manifest_document!(document)
      raise Error, 'manifest must be a JSON object' unless document.is_a?(Hash)
      raise Error, "unsupported manifest schema #{document['schema'].inspect}" unless document['schema'] == 1
      raise Error, 'manifest targets must be an array' unless document['targets'].is_a?(Array)

      document
    end

    # The applicable target of +manifest+, fully validated, with the units
    # covering +gem_names+.
    #
    # @param manifest [Hash] a document #validate_manifest_document! accepted
    # @param gem_names [Array<String>] required startup gem names
    # @return [Plan] a :live plan; #cached_policy_plan relabels it
    # @raise [UnsupportedRuntimeError] when no target matches this runtime
    # @raise [Error] for an invalid target or unit
    # @api private
    def plan_for(manifest, gem_names)
      target = target_for(manifest)
      raise Error, 'accepted policy has no recovery units' if target.fetch('units').empty?
      target.fetch('units').each { |unit| validate_unit!(unit) }
      ids = target.fetch('units').map { |unit| unit.fetch('id') }
      raise Error, 'accepted policy has duplicate unit IDs' unless ids.uniq.length == ids.length
      target.fetch('units').each do |unit|
        unless unit.fetch('members').sort == unit.fetch('packages').map { |package| package.fetch('name') }.sort
          raise Error, "unit #{unit.fetch('id')} members disagree with packages"
        end
      end
      effective = target.merge('units' => RecoveryUnitPolicy.select(target, @lich_version))
      requested = Array(gem_names).select { |name| effective.fetch('units').any? { |unit| unit_members(unit).include?(name) } }
      Plan.new(units: units_for(manifest, requested), target: effective, source: :live)
    end

    # Fetches +url+, once more after a pause when the first failure may be
    # transient (see #retryable_fetch_error?).
    #
    # @param url [String] HTTPS manifest location
    # @return [String] manifest bytes
    # @raise [StandardError] one of ACQUISITION_ERRORS after the last attempt
    # @api private
    def fetch_with_retry(url)
      attempt = 0
      begin
        attempt += 1
        fetch(url)
      rescue *ACQUISITION_ERRORS => e
        raise unless attempt < MANIFEST_FETCH_ATTEMPTS && retryable_fetch_error?(e)

        @sleeper.call(MANIFEST_RETRY_DELAY_SECONDS)
        retry
      end
    end

    # A client error such as 404 or 403 will not change on retry; a server
    # error, a non-standard CDN status such as 618, or a dropped connection may.
    #
    # @param error [Exception] one of ACQUISITION_ERRORS
    # @return [Boolean] whether a second attempt may succeed
    # @api private
    def retryable_fetch_error?(error)
      return true unless error.is_a?(OpenURI::HTTPError)

      status = error.io.respond_to?(:status) ? error.io.status.first.to_i : 0
      !(400..499).cover?(status) || [408, 429].include?(status)
    end

    # Plans from the saved manifest after a failed fetch, with the same
    # validation as a live plan.
    #
    # @param gem_names [Array<String>] required startup gem names
    # @param acquisition_error [String] why the live fetch failed
    # @return [Plan, nil] a :cached plan, or nil if no saved copy is usable
    # @api private
    def cached_policy_plan(gem_names, acquisition_error)
      cached = read_manifest_cache
      return nil unless cached

      plan = plan_for(cached.fetch(:manifest), gem_names)
      plan.source = :cached
      plan.fetched_at = cached.fetch(:fetched_at)
      plan.acquisition_error = acquisition_error
      plan
    rescue StandardError
      nil
    end

    # Reads the saved manifest when it matches this manifest URL and Lich
    # version and its digest.
    #
    # @return [Hash, nil] +:manifest+ and +:fetched_at+, or nil when there is
    #   no cache, or it is unreadable, altered, or for another manifest URL or
    #   Lich version
    # @api private
    def read_manifest_cache
      return nil unless @manifest_cache_path && File.file?(@manifest_cache_path)
      return nil if File.size(@manifest_cache_path) > MAX_MANIFEST_BYTES * 2

      wrapper = JSON.parse(File.read(@manifest_cache_path, encoding: 'UTF-8'))
      return nil unless wrapper.is_a?(Hash) && wrapper['schema'] == 1 && wrapper['url'] == @manifest_url
      # A copy saved by another Lich version was accepted for that version's
      # Gemfile; after an update, plain missing-gem checking is safer.
      return nil unless wrapper['lich_version'] == @lich_version

      text = wrapper['manifest']
      return nil unless text.is_a?(String) && wrapper['sha256'] == "sha256:#{Digest::SHA256.hexdigest(text)}"

      { manifest: validate_manifest_document!(JSON.parse(text)), fetched_at: wrapper['fetched_at'].to_s }
    rescue StandardError
      nil
    end

    # Saves +bytes+ (a manifest startup accepted) atomically, with this
    # manifest URL, Lich version, digest and fetch time. A failed write is
    # ignored: the cache only helps a later start.
    #
    # @param bytes [String] raw manifest bytes as fetched
    # @return [void]
    # @api private
    def write_manifest_cache(bytes)
      return unless @manifest_cache_path

      text = bytes.dup.force_encoding(Encoding::UTF_8)
      return unless text.valid_encoding?

      wrapper = { 'schema' => 1, 'url' => @manifest_url, 'lich_version' => @lich_version, 'fetched_at' => Time.now.utc.iso8601,
                  'sha256' => "sha256:#{Digest::SHA256.hexdigest(text)}", 'manifest' => text }
      FileUtils.mkdir_p(File.dirname(@manifest_cache_path))
      temp = "#{@manifest_cache_path}.#{Process.pid}.tmp"
      File.binwrite(temp, JSON.generate(wrapper))
      File.rename(temp, @manifest_cache_path)
    rescue StandardError
      FileUtils.rm_f(temp) if temp
      nil
    end

    def target_for(manifest)
      all_targets = manifest.fetch('targets')
      # Only a well-formed target list may report "no target for this
      # runtime"; anything malformed stays a fail-closed invalid policy.
      raise Error, 'manifest targets must not be empty' if all_targets.empty?
      unless all_targets.all? { |candidate| candidate.is_a?(Hash) && candidate['ruby_abi'].is_a?(String) && candidate['platform'].is_a?(String) }
        raise Error, 'manifest targets must each name a String ruby_abi and platform'
      end
      targets = all_targets.select do |candidate|
        candidate['ruby_abi'] == ruby_abi && candidate['platform'] == Gem::Platform.local.to_s
      end
      raise UnsupportedRuntimeError, "manifest has no target for Ruby #{ruby_abi} on #{Gem::Platform.local}" if targets.empty?
      raise Error, 'manifest has duplicate targets for this runtime' unless targets.length == 1
      target = targets.first
      raise Error, 'manifest target units must be an array' unless target['units'].is_a?(Array)
      target
    end

    # Selects units only from the exact Ruby ABI and platform that are running.
    # @param manifest [Hash]
    # @param requested [Array<String>]
    # @return [Array<Hash>]
    def units_for(manifest, requested)
      target = target_for(manifest)

      units = RecoveryUnitPolicy.select(target, @lich_version)
      raise Error, 'manifest target units must be an array' unless units.is_a?(Array)

      selected = requested.map do |name|
        unit = units.find { |candidate| unit_members(candidate).include?(name) }
        raise Error, "manifest does not approve recovery for #{name.inspect}" unless unit

        validate_unit!(unit)
        unit
      end
      selected.uniq { |unit| unit.fetch('id') }
    end

    # @param unit [Hash]
    # @return [Array<String>]
    def unit_members(unit)
      unit.is_a?(Hash) && unit['members'].is_a?(Array) ? unit['members'] : []
    end

    # @param unit [Hash]
    # @return [void]
    def validate_unit!(unit)
      raise Error, 'unit id is missing or unsafe' unless unit['id'].is_a?(String) && unit['id'].match?(SAFE_NAME)
      raise Error, "unit #{unit['id']} has no members" if unit_members(unit).empty?
      raise Error, "unit #{unit['id']} has unsafe member names" unless unit_members(unit).all? { |name| name.is_a?(String) && name.match?(SAFE_NAME) }

      artifact = unit['artifact']
      raise Error, "unit #{unit['id']} has no artifact object" unless artifact.is_a?(Hash)
      parse_https_uri!(artifact['url'], "unit #{unit['id']} artifact URL")
      require_sha256!(artifact['sha256'], "unit #{unit['id']} artifact")
      require_filename!(artifact['filename'], "unit #{unit['id']} artifact")
      raise Error, "unit #{unit['id']} has unsupported archive type" unless %w[gem zip].include?(artifact['archive'])

      packages = unit['packages']
      order = unit['install_order']
      raise Error, "unit #{unit['id']} packages must be an array" unless packages.is_a?(Array) && !packages.empty?
      raise Error, "unit #{unit['id']} install_order must be an array" unless order.is_a?(Array)
      packages.each { |package| validate_package!(package, unit['id']) }

      names = packages.map { |package| package.fetch('name') }
      unless names.uniq.length == names.length && order.sort == names.sort
        raise Error, "unit #{unit['id']} install_order must name each package exactly once"
      end
      if artifact['archive'] == 'gem' && (packages.length != 1 || packages.first['filename'] != artifact['filename'])
        raise Error, "gem unit #{unit['id']} must contain its one artifact package"
      end
    end

    # @param package [Hash]
    # @param unit_id [String]
    # @return [void]
    def validate_package!(package, unit_id)
      raise Error, "unit #{unit_id} contains an invalid package" unless package.is_a?(Hash)
      %w[name version filename sha256].each do |key|
        raise Error, "unit #{unit_id} package is missing #{key}" unless package[key].is_a?(String)
      end
      raise Error, "unit #{unit_id} package name is unsafe" unless package['name'].match?(SAFE_NAME)
      raise Error, "unit #{unit_id} package version is invalid" unless Gem::Version.correct?(package['version'])
      if package.key?('minimum')
        # A prerelease floor could only end in a repair; see
        # RecoveryUnitPolicy.canonical_release?.
        raise Error, "unit #{unit_id} package minimum is invalid" unless RecoveryUnitPolicy.canonical_release?(package['minimum'])
        raise Error, "unit #{unit_id} package minimum is above its version" if Gem::Version.new(package['minimum']) > Gem::Version.new(package['version'])
      end
      if package.key?('self_build_equivalent') && ![true, false].include?(package['self_build_equivalent'])
        raise Error, "unit #{unit_id} package self_build_equivalent must be true or false"
      end
      require_filename!(package['filename'], "unit #{unit_id} package")
      raise Error, "unit #{unit_id} package filename must end in .gem" unless package['filename'].end_with?('.gem')
      require_sha256!(package['sha256'], "unit #{unit_id} package")
    end

    # Downloads and verifies an entire unit before any runtime package is
    # changed. Native units are later handed to a detached replacement helper.
    # @param unit [Hash]
    # @param work_dir [String]
    # @param artifact_cache [Hash] verified artifacts indexed by immutable identity
    # @return [Hash]
    def stage_unit(unit, work_dir, artifact_cache)
      artifact = unit.fetch('artifact')
      staged_artifact = stage_artifact(artifact, work_dir, artifact_cache)
      artifact_path = staged_artifact.fetch(:path)
      package_dir = staged_artifact.fetch(:package_dir)

      package_paths = unit.fetch('packages').to_h do |package|
        path = artifact.fetch('archive') == 'gem' ? artifact_path : File.join(package_dir, package.fetch('filename'))
        verify_file!(path, package.fetch('sha256'), "#{package.fetch('name')} gem")
        [package.fetch('name'), path]
      end
      { unit: unit, package_paths: package_paths }
    rescue StagingTimeoutError, Timeout::Error
      raise StagingTimeoutError, 'Recovery download or staging exceeded its time budget'
    rescue Error, OpenURI::HTTPError, SocketError, SystemCallError => e
      raise Error, "Could not stage recovery unit #{unit.fetch('id')}: #{e.message}"
    end

    # Downloads and, for ZIPs, extracts an artifact only once per recovery
    # workspace. URL, digest, filename, and archive type together make the
    # cache key immutable and prevent one manifest entry from reusing a merely
    # similarly named artifact from another entry.
    # @param artifact [Hash]
    # @param work_dir [String]
    # @param artifact_cache [Hash]
    # @return [Hash]
    def stage_artifact(artifact, work_dir, artifact_cache)
      identity = [artifact.fetch('url'), artifact.fetch('sha256'), artifact.fetch('filename'), artifact.fetch('archive')]
      return artifact_cache.fetch(identity) if artifact_cache.key?(identity)

      cache_dir = File.join(work_dir, 'artifacts', Digest::SHA256.hexdigest(identity.join("\0")))
      artifact_path = File.join(cache_dir, artifact.fetch('filename'))
      FileUtils.mkdir_p(cache_dir)
      download_to(artifact.fetch('url'), artifact_path)
      verify_file!(artifact_path, artifact.fetch('sha256'), 'recovery artifact')

      package_dir = artifact_path
      if artifact.fetch('archive') == 'zip'
        package_dir = File.join(cache_dir, 'packages')
        FileUtils.mkdir_p(package_dir)
        @extract_zip.call(artifact_path, package_dir)
      end
      artifact_cache[identity] = { path: artifact_path, package_dir: package_dir }
    end

    # @param staged_units [Array<Hash>]
    # @param force [Boolean]
    # @return [Array<String>] installed package names
    def install_staged_unit(staged, force:)
      unit = staged.fetch(:unit)
      packages = unit.fetch('packages')
      pending = force ? packages : packages.reject { |package| package_installed?(package) }
      return [] if pending.empty?

      packages_by_name = packages.to_h { |package| [package.fetch('name'), package] }
      unit.fetch('install_order').filter_map do |name|
        package = packages_by_name.fetch(name)
        next unless pending.include?(package)

        @install_gem.call(staged.fetch(:package_paths).fetch(name), @gem_home)
        name
      end
    end

    # Checks, before anything is installed or scheduled, that RubyGems will be
    # able to write everywhere Gem::Installer#install writes for these gems.
    #
    # Every directory gets a real write probe. The plugins directory, and the
    # bin directory when a staged gem has executables, are also checked with
    # File.writable?, because Gem::Installer#ensure_writable_dir refuses them
    # when that is false. plugins is checked that way only when some staged
    # gem will reach Gem::Installer#generate_plugins, which returns before
    # the check when a newer version of that gem is installed and stays
    # installed (+keeps_installed_newer+). On Windows, File.writable? false
    # means the folder has the read-only attribute, which Windows itself
    # ignores for writes into a folder; other
    # directories are not checked that way, since RubyGems would install into
    # them anyway. A directory that does not exist yet skips that check (the
    # one RubyGems creates carries no such flag) and is probed through its
    # nearest existing parent, which is where RubyGems would create it.
    #
    # @param staged_units [Array<Hash>] units from #stage_unit
    # @param keeps_installed_newer [Boolean] whether installed versions newer
    #   than a staged package stay installed while it is installed
    # @return [void]
    # @raise [GemHomeNotWritableError] naming the directory and how to fix it
    def verify_gem_home_writable!(staged_units, keeps_installed_newer:)
      plugins = Gem.plugindir(@gem_home)
      attribute_checked = []
      attribute_checked << plugins if reaches_generate_plugins?(staged_units, keeps_installed_newer)
      attribute_checked << Gem.bindir(@gem_home) if staged_executables?(staged_units)
      probed = ([@gem_home] + GEM_HOME_WRITE_DIRS.map { |name| File.join(@gem_home, name) } + [plugins] + attribute_checked).uniq

      attribute_checked.each do |dir|
        raise GemHomeNotWritableError, read_only_dir_message(dir) if File.directory?(dir) && !File.writable?(dir)
      end
      probed.each { |dir| probe_dir_write!(nearest_existing_dir(dir)) }
    end

    # Gem::Installer#generate_plugins returns early, before checking the
    # plugins directory, when Gem::Specification.latest_spec_for(name) is
    # newer than the gem being installed. This asks the same question the
    # same way: latest_spec_for counts installed specs of any platform,
    # where find_all_by_name keeps only those matching this one.
    # @param staged_units [Array<Hash>]
    # @param keeps_installed_newer [Boolean]
    # @return [Boolean] whether installing some staged package checks plugins
    def reaches_generate_plugins?(staged_units, keeps_installed_newer)
      return true unless keeps_installed_newer

      staged_units.flat_map { |staged| staged.fetch(:unit).fetch('packages') }.any? do |package|
        latest = Gem::Specification.latest_spec_for(package.fetch('name'))
        !(latest && latest.version > Gem::Version.new(package.fetch('version')))
      end
    end

    # A package whose spec cannot be read counts as having none; installing
    # it then fails with RubyGems' own error, which says more than this could.
    # @param staged_units [Array<Hash>]
    # @return [Boolean] whether any staged gem installs executables
    def staged_executables?(staged_units)
      staged_units.any? do |staged|
        staged.fetch(:package_paths).each_value.any? do |path|
          !Gem::Package.new(path).spec.executables.empty?
        rescue Gem::Exception
          false
        end
      end
    end

    # @param dir [String]
    # @return [String] +dir+, or its nearest ancestor that is a directory
    def nearest_existing_dir(dir)
      dir = File.dirname(dir) until File.directory?(dir) || File.dirname(dir) == dir
      dir
    end

    # Creates and removes an empty file in +dir+.
    # @param dir [String]
    # @return [void]
    # @raise [GemHomeNotWritableError] if the file cannot be created
    def probe_dir_write!(dir)
      probe = File.join(dir, ".lich-write-probe-#{Process.pid}-#{SecureRandom.hex(4)}")
      File.open(probe, File::WRONLY | File::CREAT | File::EXCL) { nil }
    rescue Errno::EACCES, Errno::EPERM, Errno::EROFS => e
      raise GemHomeNotWritableError, denied_dir_message(dir, e)
    ensure
      begin
        File.delete(probe) if probe && File.exist?(probe)
      rescue SystemCallError
        nil
      end
    end

    # @param dir [String]
    # @return [String] one line naming +dir+ and how to clear the flag
    def read_only_dir_message(dir)
      if Gem.win_platform?
        native = dir.tr('/', '\\')
        "#{native} is marked read-only, so gems cannot be installed. Open a Command Prompt and run: attrib -R \"#{native}\""
      else
        "#{dir} is not writable, so gems cannot be installed. Make it writable for your user (chmod u+w \"#{dir}\")."
      end
    end

    # @param dir [String] the directory, or the lock file, that refused the write
    # @param error [SystemCallError]
    # @return [String] one line naming +dir+ and the refusal
    def denied_dir_message(dir, error)
      shown = Gem.win_platform? ? dir.tr('/', '\\') : dir
      reason = error.class.name.split('::').last
      "Writing to #{shown} was denied (#{reason}), so gems cannot be installed. Give your account permission to modify it."
    end

    # A unit containing native gems cannot safely be overwritten while the
    # Lich Ruby process is alive. It is replaced as one coherent suite after
    # this process exits, rather than mixing old and new native components.
    # @param unit [Hash]
    # @return [Boolean]
    def native_runtime_unit?(unit)
      Gem.win_platform? && unit.fetch('packages').any? do |package|
        package.fetch('filename').end_with?("-#{Gem::Platform.local}.gem")
      end
    end

    # @param staged [Hash]
    # @param work_dir [String]
    # @return [void]
    def schedule_runtime_replacement(staged_units, work_dir, preserve_newer: false)
      packages = {}
      Array(staged_units).each do |staged|
        by_name = staged.fetch(:unit).fetch('packages').to_h { |package| [package.fetch('name'), package] }
        staged.fetch(:unit).fetch('install_order').each do |name|
          package = by_name.fetch(name)
          if packages.key?(name) && RecoveryUnitPolicy.package_identity(packages[name], Gem::Platform.local.to_s) != RecoveryUnitPolicy.package_identity(package, Gem::Platform.local.to_s)
            raise Error, "conflicting replacement package identities for #{name}"
          end
          packages[name] ||= package.merge('path' => staged.fetch(:package_paths).fetch(name))
        end
      end
      payload_path = File.join(work_dir, 'native-runtime-replacement.json')
      payload = {
        'schema'         => 1,
        'parent_pid'     => Process.pid,
        'gem_home'       => @gem_home,
        'temp_dir'       => @temp_dir,
        'work_dir'       => work_dir,
        'packages'       => packages.values,
        'preserve_newer' => preserve_newer,
        'lich_version'   => @lich_version,
        'restart'        => restart_target
      }
      File.write(payload_path, JSON.generate(payload))
      @helper_launcher.call(payload_path)
    rescue SystemCallError => e
      raise Error, "Could not start the hidden native gem replacement helper: #{e.message}"
    end

    # What the helper relaunches once the replacement is done, or nil when
    # GemCheck asked for no relaunch (a one-shot command: its relaunch would
    # run with output discarded, and its arguments can carry passwords that
    # would otherwise be written into the payload). GemCheck hands over an
    # argument list without secret arguments, so the payload a failed
    # replacement leaves behind holds no password (#2408); only a direct
    # caller passing +relaunch: true+ gets this process's ARGV as it is.
    #
    # @return [Hash, nil] program, argv and chdir for the relaunch
    def restart_target
      return nil unless @relaunch

      { 'program' => File.expand_path($PROGRAM_NAME), 'argv' => @relaunch == true ? ARGV : @relaunch, 'chdir' => Dir.pwd }
    end

    # @param payload_path [String]
    # @return [Integer] helper process id
    def launch_windows_helper(payload_path)
      raise Error, 'native runtime replacement is only supported on Windows' unless Gem.win_platform?

      helper_path = File.join(File.dirname(payload_path), 'run-native-runtime-replacement.rb')
      File.write(helper_path, <<~RUBY)
        require #{File.expand_path(__FILE__).inspect}
        exit(Lich::DependencyRecovery.run_windows_replacement(ARGV.fetch(0)) ? 0 : 1)
      RUBY
      Process.spawn(
        rubyw_binary, helper_path, payload_path,
        chdir: Dir.pwd, out: File::NULL, err: File::NULL
      )
    end

    # @return [String] no-console Ruby executable on Windows
    def rubyw_binary
      candidate = RbConfig.ruby.sub(/ruby(?:\.exe)?\z/i, 'rubyw.exe')
      File.file?(candidate) ? candidate : RbConfig.ruby
    end

    # @param package [Hash]
    # @return [Boolean]
    def package_installed?(package)
      requirement = Gem::Requirement.new("= #{package.fetch('version')}")
      Gem::Specification.find_all_by_name(package.fetch('name'), requirement).any?
    end

    # Performs the destructive portion only after the original Ruby process is
    # gone. Every old package is moved, not deleted, until the complete new suite
    # is installed and its exact manifest versions are registered. Journals are
    # updated before installation and after each successful backup move so a
    # partial failure cannot discard ownership information needed for rollback.
    # @param payload [Hash]
    # @return [void]
    def run_windows_replacement!(payload)
      validate_replacement_payload!(payload)
      wait_for_parent_exit(payload.fetch('parent_pid'))
      with_install_lock do
        # Lich's temp directory can be on another drive. Keep runtime moves
        # on the gem filesystem so they cannot become copy/delete operations.
        rollback_dir = Dir.mktmpdir('.lich-previous-runtime-', @gem_home)
        moved = []
        replacements = []
        plugin_stubs = {}
        begin
          plugin_stubs = plugin_stub_snapshot(payload.fetch('packages'))
          backup_existing_packages(payload.fetch('packages'), rollback_dir, moved, preserve_newer: payload['preserve_newer'] == true)
          refresh_rubygems!
          payload.fetch('packages').each do |package|
            verify_file!(package.fetch('path'), package.fetch('sha256'), "#{package.fetch('name')} gem")
            paths = replacement_package_paths(package)
            paths.each do |path|
              raise Error, "replacement gem path is outside Ruby runtime: #{path}" unless path_within?(path, @gem_home)
              backup_path(path, rollback_dir, moved) if File.exist?(path)
            end
            replacements.concat(paths)
            @install_gem.call(package.fetch('path'), @gem_home)
          end
          verify_replacement!(payload.fetch('packages'))
        rescue StandardError => error
          failures = []
          [-> { remove_replacement_packages(replacements) }, -> { restore_backup(moved) },
           -> { restore_plugin_stubs(plugin_stubs) }].each do |rollback|
            rollback.call
          rescue StandardError => rollback_error
            failures << rollback_error.message
          end
          unless failures.empty?
            raise Error, "#{error.message}; rollback incomplete: #{failures.join('; ')}; backups retained in #{rollback_dir}"
          end
          remove_empty_backup_directories(rollback_dir)
          raise
        end
        cleanup_workspace(rollback_dir)
      end
      cleanup_workspace(payload.fetch('work_dir'))
      restart_lich(payload.fetch('restart')) if payload.fetch('restart')
    end

    # @param payload [Hash]
    # @return [void]
    def validate_replacement_payload!(payload)
      raise Error, 'invalid native runtime replacement payload' unless payload.is_a?(Hash) && payload['schema'] == 1
      %w[parent_pid gem_home temp_dir work_dir packages restart].each do |key|
        raise Error, "native runtime replacement payload is missing #{key}" unless payload.key?(key)
      end
      raise Error, 'native runtime replacement packages must be an array' unless payload['packages'].is_a?(Array) && !payload['packages'].empty?
      validate_restart!(payload['restart']) unless payload['restart'].nil?
      payload['packages'].each { |package| validate_package!(package, 'native runtime replacement') }
      unless payload['packages'].all? { |package| File.file?(package['path']) && path_within?(package['path'], payload['work_dir']) }
        raise Error, 'native runtime replacement package path is unsafe'
      end
    end

    # A nil restart (a one-shot command, see #restart_target) is valid and
    # means the helper relaunches nothing.
    #
    # @param restart [Object] the payload's restart entry
    # @return [void]
    def validate_restart!(restart)
      raise Error, 'native runtime replacement restart data must be an object' unless restart.is_a?(Hash)
      raise Error, 'native runtime replacement restart arguments must be an array' unless restart['argv'].is_a?(Array)
      raise Error, 'native runtime replacement program is invalid' unless File.file?(restart['program'])
      raise Error, 'native runtime replacement working directory is invalid' unless Dir.exist?(restart['chdir'])
    end

    # @param pid [Integer, String] process id of the Lich that scheduled the replacement
    # @param timeout [Numeric] seconds to wait before giving up
    # @return [void]
    # @raise [Error] if Lich is still running when the timeout expires
    def wait_for_parent_exit(pid, timeout: PARENT_EXIT_TIMEOUT_SECONDS)
      pid = Integer(pid)
      return wait_for_windows_process_exit(pid, timeout) if Gem.win_platform?

      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
      loop do
        Process.kill(0, pid)
        raise Error, parent_exit_timeout_message if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

        sleep 0.1
      rescue Errno::ESRCH
        return
      end
    end

    # Waits on the process handle, which is signalled when the process exits
    # even while other processes still hold handles to it.
    # @param pid [Integer]
    # @param timeout [Numeric] seconds
    # @return [void]
    # @raise [Error] on timeout, or when Windows cannot open or wait on the process
    def wait_for_windows_process_exit(pid, timeout)
      handle, error = @windows_process_api.open(pid)
      unless handle
        # Windows reports a process id that names no process as an invalid
        # parameter: Lich has already exited and nothing holds its handle.
        return if error == WindowsProcessApi::ERROR_INVALID_PARAMETER

        raise Error, "could not open Lich process #{pid} to wait for it to exit (Windows error #{error})"
      end

      begin
        result, error = @windows_process_api.wait(handle, (timeout * 1000).ceil)
        return if result == WindowsProcessApi::WAIT_OBJECT_0
        raise Error, parent_exit_timeout_message if result == WindowsProcessApi::WAIT_TIMEOUT

        raise Error, "could not wait for Lich process #{pid} to exit (wait result #{result}, Windows error #{error})"
      ensure
        @windows_process_api.close(handle)
      end
    end

    # @return [String]
    def parent_exit_timeout_message
      'timed out waiting for Lich to exit before native gem replacement'
    end

    # Moves aside every installed copy of +packages+ in this runtime's gem
    # home, so the replacement installs cleanly and a failure can restore them.
    #
    # A copy RubyGems finds in another gem directory, such as the per-user one
    # that `gem install --user-install` fills (~/.local/share/gem/ruby/X.Y.0)
    # or another GEM_PATH entry, is not part of this runtime, and Lich never
    # moves or deletes files outside its gem home. The accepted-version repair
    # (+preserve_newer+) leaves such a copy in place: startup keeps a strictly
    # newer copy and otherwise activates the accepted build this replacement
    # installs. Any other repair raises instead, since it runs after a load
    # failure the outside copy may be causing, and startup could select that
    # copy again. A copy in the Ruby installation's own gem directory, outside
    # a gem home the player set with GEM_HOME, also raises: Lich does not
    # install a second runtime into a player's GEM_HOME.
    #
    # @param packages [Array<Hash>]
    # @param rollback_dir [String]
    # @param moved [Array<Array<String>>] caller-owned journal updated per move
    # @param preserve_newer [Boolean] keep copies newer than the accepted
    #   version, and copies in other gem directories
    # @return [Array<Array<String>>] original and temporary paths
    # @raise [Error] for a copy outside the gem home that must stay in place
    # @api private
    def backup_existing_packages(packages, rollback_dir, moved, preserve_newer: false)
      names = packages.map { |package| package.fetch('name') }.uniq
      specs = names.flat_map { |name| Gem::Specification.find_all_by_name(name) }.uniq(&:loaded_from)
      specs.each do |spec|
        expected = packages.find { |package| package.fetch('name') == spec.name }
        # Classify the directory first, so a newer copy in the Ruby
        # installation's gem directory still stops a repair into a player's
        # GEM_HOME.
        unless same_dir?(spec.base_dir, @gem_home)
          next if preserve_newer && !same_dir?(spec.base_dir, Gem.default_dir)

          raise Error, "installed gem path is outside Ruby runtime: #{spec.full_gem_path}"
        end
        next if preserve_newer && spec.version > Gem::Version.new(expected.fetch('version'))

        [spec.full_gem_path, spec.loaded_from, spec.extension_dir].each do |path|
          next unless File.exist?(path)
          raise Error, "installed gem path is outside Ruby runtime: #{path}" unless path_within?(path, @gem_home)

          backup_path(path, rollback_dir, moved)
        end
      end
      moved
    end

    # @param path [String] existing registered or interrupted-install path
    # @param rollback_dir [String]
    # @param moved [Array<Array<String>>]
    # @return [void]
    def backup_path(path, rollback_dir, moved)
      destination = File.join(rollback_dir, path.delete_prefix(File.expand_path(@gem_home)).sub(%r{\A[\\/]}, ''))
      raise Error, "backup destination already exists: #{destination}" if File.exist?(destination) || File.symlink?(destination)

      FileUtils.mkdir_p(File.dirname(destination))
      FileUtils.mv(path, destination)
      moved << [path, destination]
    end

    # Tracks gem directories, gemspecs and native extension directories before
    # installation, which may fail before writing a spec. RubyGems plugin stubs
    # are rolled back separately (#plugin_stub_snapshot, #restore_plugin_stubs).
    # RubyGems cache files and executables are outside this rollback contract;
    # a leftover cached .gem does not register an installed package.
    # @param package [Hash] verified local artifact
    # @return [Array<String>] replacement-owned runtime paths
    def replacement_package_paths(package)
      installer = Gem::Installer.at(package.fetch('path'), install_dir: @gem_home)
      installer.spec.loaded_from = installer.spec_file
      [installer.gem_dir, installer.spec_file, installer.spec.extension_dir].uniq
    end

    # The RubyGems plugin stubs (+plugins/<name>_plugin.rb+ in the gem home)
    # that installing +packages+ can write or remove, with their current bytes,
    # or nil where none exists yet. Gem::Installer writes a stub for each gem with a
    # rubygems_plugin.rb (the GTK family's gobject-introspection, glib2 and
    # others), outside the gem's own folder, so rolling back the gem folders
    # alone leaves a stub pointing at a removed gem and every later RubyGems
    # command reports a plugin load error. The stubs are recorded, not moved,
    # so a successful install that RubyGems leaves a newer gem's stub alone
    # for (Gem::Installer#generate_plugins) loses nothing.
    # @param packages [Array<Hash>] with 'path' to each verified .gem
    # @return [Hash{String=>String, nil}] stub path => prior bytes or nil
    # @api private
    def plugin_stub_snapshot(packages)
      plugins = Gem.plugindir(@gem_home)
      packages.each_with_object({}) do |package, stubs|
        spec = Gem::Installer.at(package.fetch('path'), install_dir: @gem_home).spec
        # Spec#plugins globs the installed files, which do not exist yet, so
        # match the package's file list the way that glob would.
        sources = spec.files.select do |file|
          spec.require_paths.include?(File.dirname(file)) && File.basename(file).match?(/\Arubygems#{Gem.plugin_suffix_regexp}/)
        end
        targets = sources.map { |plugin| File.join(plugins, "#{spec.name}_plugin#{File.extname(plugin)}") }
        # A replacement without a plugin makes Gem::Installer#remove_plugins_for
        # delete this gem's existing stubs, so record those too, with the same
        # pattern it uses (it cannot match another gem's stub).
        targets |= Gem::Util.glob_files_in_dir("#{spec.name}#{Gem.plugin_suffix_pattern}", plugins)
        targets.each { |path| stubs[path] = File.file?(path) ? File.binread(path) : nil }
      end
    end

    # Puts the plugin stubs back exactly as #plugin_stub_snapshot found them:
    # removes a stub the failed install created, and rewrites one it changed.
    # @param stubs [Hash{String=>String, nil}]
    # @return [void]
    # @api private
    def restore_plugin_stubs(stubs)
      failures = []
      stubs.each do |path, bytes|
        next unless path_within?(path, @gem_home)

        if bytes.nil?
          FileUtils.rm_f(path)
        elsif !File.file?(path) || File.binread(path) != bytes
          File.binwrite(path, bytes)
        end
      rescue StandardError => error
        failures << error.message
      end
      raise Error, failures.join('; ') unless failures.empty?
    end

    # Restores every available backup even if another path cannot be restored.
    # Never move into an occupied destination or delete a recoverable backup.
    # @param moved [Array<Array<String>>]
    # @return [void]
    def restore_backup(moved)
      failures = []
      moved.reverse_each do |original, temporary|
        raise Error, "backup is missing: #{temporary}" unless File.exist?(temporary)
        raise Error, "restore destination is occupied: #{original}" if File.exist?(original)

        FileUtils.mkdir_p(File.dirname(original))
        FileUtils.mv(temporary, original)
      rescue StandardError => error
        failures << error.message
      end
      refresh_rubygems!
      raise Error, failures.join('; ') unless failures.empty?
    end

    # Remove empty rollback scaffolding without deleting retained content or
    # following symlinks. Cleanup must not replace the original recovery error.
    # @param path [String]
    # @return [void]
    def remove_empty_backup_directories(path)
      return unless File.lstat(path).directory?

      Dir.children(path).each do |entry|
        remove_empty_backup_directories(File.join(path, entry))
      end
      Dir.rmdir(path)
    rescue SystemCallError
      nil
    end

    # Removes only paths claimed before attempted installs, not all registered
    # versions of the requested gems. Continue so one locked path does not
    # prevent other packages from being restored.
    # @param paths [Array<String>] replacement-owned runtime paths
    # @return [void]
    def remove_replacement_packages(paths)
      failures = []
      paths.uniq.each do |path|
        FileUtils.remove_entry(path) if File.exist?(path) && path_within?(path, @gem_home)
      rescue StandardError => error
        failures << error.message
      end
      refresh_rubygems!
      raise Error, failures.join('; ') unless failures.empty?
    end

    # @param packages [Array<Hash>]
    # @return [void]
    def verify_replacement!(packages)
      refresh_rubygems!
      packages.each do |package|
        requirement = Gem::Requirement.new("= #{package.fetch('version')}")
        # Only a copy in this gem home counts: one left in another gem
        # directory (see #backup_existing_packages) is not the replacement.
        installed = Gem::Specification.find_all_by_name(package.fetch('name'), requirement)
                                      .select { |spec| same_dir?(spec.base_dir, @gem_home) }
        raise Error, "#{package.fetch('name')} was not installed during native runtime replacement" if installed.empty?
      end
      entrypoints = %w[gtk3 sqlite3] & packages.map { |package| package.fetch('name') }
      verify_native_load!(packages, entrypoints) unless entrypoints.empty?
    end

    # Check the native recovery entry points used by init.rb in a fresh process, before
    # discarding the prior suite. Loading it here would lock its native DLLs
    # and prevent rollback on Windows. A failed check never relaunches Lich.
    # @param packages [Array<Hash>]
    # @param entrypoints [Array<String>]
    # @return [void]
    def verify_native_load!(packages, entrypoints)
      label = entrypoints.include?('gtk3') ? 'GTK runtime' : 'sqlite3 runtime'
      # The replacement gems must come from the gem home, but their runtime
      # dependencies may be gems the Ruby installation itself ships (rake,
      # for the GTK family), which live in its default gem directory. That is
      # a different directory when RubyInstaller is installed for all users:
      # its operating_system.rb then sets GEM_HOME to the per-user gem
      # directory. So the check searches both, and confirms that every
      # replacement it activated came from the gem home.
      script = <<~RUBY
        require 'rubygems'
        home = ARGV.shift
        Gem.use_paths(home, [home, ARGV.shift].uniq)
        ARGV.each_slice(2) do |name, version|
          gem(name, "= \#{version}")
          loaded = Gem.loaded_specs.fetch(name)
          raise "\#{name} \#{version} was activated from \#{loaded.base_dir}, not the replacement gem home" unless File.identical?(loaded.base_dir, home)
        end
        #{entrypoints.inspect}.each { |name| require name }
      RUBY
      versions = packages.flat_map { |package| [package.fetch('name'), package.fetch('version')] }
      # RubyGems can activate a parent bundle before this script starts, even
      # without RUBYOPT. Verify the manifest's gems in the replacement home.
      environment = {
        'GEM_HOME' => @gem_home, 'GEM_PATH' => [@gem_home, Gem.default_dir].uniq.join(File::PATH_SEPARATOR), 'RUBYOPT' => nil, 'RUBYLIB' => nil,
        'BUNDLER_SETUP' => nil, 'RUBYGEMS_GEMDEPS' => nil
      }
      Tempfile.create(['lich-native-load-', '.log'], @temp_dir) do |log|
        pid = Process.spawn(environment, rubyw_binary, '-e', script, @gem_home, Gem.default_dir, *versions, out: log, err: log)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + NATIVE_LOAD_TIMEOUT_SECONDS
        loop do
          if (finished = Process.waitpid2(pid, Process::WNOHANG))
            pid = nil
            break if finished.last.success?

            log.rewind
            raise Error, "#{label} could not load after replacement: #{log.read.strip}"
          end
          raise Error, "timed out checking the replacement #{label}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

          sleep 0.05
        end
      ensure
        if pid
          begin
            Process.kill('KILL', pid)
          rescue Errno::ESRCH
            nil
          end
          Process.waitpid(pid)
        end
      end
    end

    # @param restart [Hash]
    # @return [Integer]
    def restart_lich(restart)
      Process.spawn(
        rubyw_binary, restart.fetch('program'), *restart.fetch('argv'),
        chdir: restart.fetch('chdir'), out: File::NULL, err: File::NULL
      )
    rescue SystemCallError => e
      raise Error, "Could not restart Lich after native gem replacement: #{e.message}"
    end

    # @param path [String]
    # @return [void]
    def cleanup_workspace(path)
      FileUtils.remove_entry(path) if Dir.exist?(path)
    rescue SystemCallError
      # Successful recovery must not be turned into a failed relaunch merely
      # because a temporary file is being released late by Windows.
      nil
    end

    # Whether two paths name the same directory, such as a gem's +base_dir+
    # and the gem home. A gem directory nested inside the gem home is not it.
    # @param path [String]
    # @param other [String]
    # @return [Boolean]
    def same_dir?(path, other)
      File.expand_path(path) == File.expand_path(other)
    end

    # @param path [String]
    # @param root [String]
    # @return [Boolean]
    def path_within?(path, root)
      expanded_path = File.expand_path(path)
      expanded_root = File.expand_path(root)
      expanded_path == expanded_root || expanded_path.start_with?("#{expanded_root}#{File::SEPARATOR}")
    end

    # @param url [String]
    # @param destination [String]
    # @return [void]
    def download_to(url, destination)
      uri = parse_https_uri!(url, 'artifact URL')
      if @http_get
        File.binwrite(destination, @http_get.call(url))
        return
      end

      uri.open(http_open_options) do |remote|
        final_uri = remote.base_uri
        parse_https_uri!(final_uri.to_s, 'redirected artifact URL') if final_uri
        File.open(destination, 'wb') { |file| IO.copy_stream(remote, file) }
      end
    rescue Errno::EACCES, Errno::EROFS => e
      raise Error, "Cannot write downloaded artifact to #{destination}: #{e.message}"
    end

    # @param url [String]
    # @return [String]
    def fetch(url)
      uri = parse_https_uri!(url, 'manifest URL')
      if @http_get
        bytes = @http_get.call(url)
        raise Error, 'manifest exceeds size limit' if bytes.bytesize > MAX_MANIFEST_BYTES
        return bytes
      end

      # Asking for identity stops Net::HTTP from decoding gzip itself: it
      # returns a cut-short compressed body as whatever prefix it had decoded,
      # without raising. Here the body arrives as sent, so it can be checked
      # against Content-Length and then decoded in full (#decode_manifest).
      uri.open(http_open_options.merge('Accept-Encoding' => 'identity')) do |remote|
        final_uri = remote.base_uri
        parse_https_uri!(final_uri.to_s, 'redirected manifest URL') if final_uri
        # read returns nil for an empty body: headers and then a closed
        # connection.
        bytes = remote.read(MAX_MANIFEST_BYTES + 1) || ''.b
        raise Error, 'manifest exceeds size limit' if bytes.bytesize > MAX_MANIFEST_BYTES
        raise IncompleteTransferError, 'manifest body was empty' if bytes.empty?

        require_complete_body!(bytes, remote)
        decode_manifest(bytes, remote)
      end
    end

    # Decodes a manifest body a server compressed although #fetch asked for
    # identity. The whole gzip stream is read and its footer checked, so a
    # cut-short body raises a Zlib::Error (an acquisition error) rather than
    # yielding a prefix of the JSON.
    #
    # @param bytes [String] the body as sent
    # @param remote [OpenURI::Meta] the response, for its Content-Encoding
    # @return [String] the decoded manifest
    # @raise [UnsupportedEncodingError] for an encoding other than gzip or deflate
    # @raise [IncompleteTransferError] when the body decodes to nothing
    # @raise [Zlib::Error] when the compressed body is damaged or incomplete
    # @api private
    def decode_manifest(bytes, remote)
      codings = Array(remote.respond_to?(:content_encoding) ? remote.content_encoding : []).map { |coding| coding.to_s.downcase }
      codings.reverse.reject { |coding| %w[identity none].include?(coding) }.reduce(bytes) do |body, coding|
        decoded = case coding
                  when 'gzip', 'x-gzip'
                    reader = Zlib::GzipReader.new(StringIO.new(body))
                    (reader.read(MAX_MANIFEST_BYTES + 1) || ''.b).tap { reader.finish }
                  when 'deflate'
                    inflate_bounded(body)
                  else
                    raise UnsupportedEncodingError, "manifest Content-Encoding #{coding} is not supported"
                  end
        raise Error, 'manifest exceeds size limit' if decoded.bytesize > MAX_MANIFEST_BYTES
        # As for an uncompressed body: an empty published manifest is a failed
        # download, not invalid policy.
        raise IncompleteTransferError, 'manifest body decoded to nothing' if decoded.empty?

        decoded
      end
    end

    # Inflates a deflate body in chunks, stopping once the output passes
    # MAX_MANIFEST_BYTES instead of building the whole decoded string first.
    #
    # @param body [String] zlib-wrapped deflate data
    # @return [String] the decoded body, at most MAX_MANIFEST_BYTES + 1 bytes
    #   short of raising
    # @raise [Error] when the output exceeds MAX_MANIFEST_BYTES
    # @raise [Zlib::Error] when the stream is damaged or ends early
    # @api private
    def inflate_bounded(body)
      inflater = Zlib::Inflate.new
      decoded = +''.b
      inflater.inflate(body) do |chunk|
        decoded << chunk
        raise Error, 'manifest exceeds size limit' if decoded.bytesize > MAX_MANIFEST_BYTES
      end
      inflater.finish
      raise Zlib::BufError, 'deflate body ended early' unless inflater.finished?

      decoded
    ensure
      inflater&.close
    end

    # Net::HTTP returns a body cut short by a closed connection without
    # raising. Compares it with Content-Length when that header describes the
    # returned bytes: an unranged response, compressed or not (#fetch reads
    # the body as sent).
    #
    # @param bytes [String] the body as read
    # @param remote [OpenURI::Meta] the response, for its headers
    # @return [void]
    # @raise [IncompleteTransferError] when fewer bytes arrived than announced
    # @api private
    def require_complete_body!(bytes, remote)
      meta = remote.respond_to?(:meta) ? remote.meta : {}
      return if meta['content-range']

      length = meta['content-length'].to_s
      return unless length.match?(/\A\d+\z/)
      return if bytes.bytesize >= length.to_i

      raise IncompleteTransferError, "manifest body ended after #{bytes.bytesize} of #{length} bytes"
    end

    # Installs from a verified local file. No resolver is invoked here: all
    # dependencies must appear in the manifest unit's explicit install order.
    # @param gem_path [String]
    # @param gem_home [String]
    # @return [void]
    def install_gem_file(gem_path, gem_home)
      Gem::Installer.at(gem_path, install_dir: gem_home, ignore_dependencies: true,
                        wrappers: false, force: true).install
    rescue Errno::EACCES, Errno::EROFS => e
      raise Error, "Cannot install #{File.basename(gem_path)} into #{gem_home}: #{e.message}"
    end

    # Extracts a ZIP after the outer archive was hashed. The bundle producer
    # must place declared .gem files at its archive root; package filenames are
    # constrained to prevent manifest-controlled path traversal.
    #
    # Extraction runs in-process (Lich::Archive) on every platform. It used
    # to start PowerShell through a hidden WScript launcher on Windows, which
    # failed with no diagnostics wherever the execution policy blocked scripts
    # (Restricted is the Windows client default), Windows Script Host was
    # disabled, or security software stopped the launcher.
    # @param zip_path [String]
    # @param destination [String]
    # @return [void]
    def extract_zip_file(zip_path, destination)
      # Loaded here, not at the top: Ruby4Lich5 runs each supported release's
      # startup policy from a pinned copy of only its reviewed files
      # (accepted_gem_policy, dependency_recovery, recovery_unit_policy,
      # runtime_gem_contract, startup_policy_compatibility), so loading this
      # file must not need anything outside that set.
      # The require stays outside the rescued block below: a rescue clause
      # naming Archive::Error would itself raise NameError if the file
      # failed to load. A missing file (LoadError) or one cut short on disk,
      # say by an interrupted update (SyntaxError), raises a ScriptError,
      # which is not a StandardError: left alone it would escape #recover's
      # boot guard and GemCheck (a silent crash under rubyw). A file cut
      # mid-word can instead raise a NameError as it loads, and one cut at a
      # line boundary, or emptied (FileUtils.copy_entry truncates before it
      # writes), can load cleanly and define nothing, which the check after
      # the require catches. Each is reported as a recovery Error naming the
      # file.
      begin
        require_relative 'archive'
      rescue LoadError => e
        raise Error, "Recovery cannot extract archives: #{library_path(e)} is missing (#{e.message})"
      rescue ScriptError, StandardError => e
        raise Error, "Recovery cannot extract archives: #{library_path(e, 'lib/archive.rb')} cannot be loaded (#{e.class}: #{e.message.lines.first.to_s.strip})"
      end
      if (undefined = undefined_archive_reader)
        raise Error, "Recovery cannot extract archives: #{undefined} loaded but does not define the archive reader"
      end
      begin
        Archive.extract_zip(zip_path, destination)
      rescue Archive::Error => e
        raise Error, "Could not extract #{File.basename(zip_path)} into #{destination}: #{e.message}"
      rescue Errno::EACCES, Errno::EROFS => e
        raise Error, "Cannot extract #{File.basename(zip_path)} into #{destination}: #{e.message}"
      rescue SystemCallError => e
        raise Error, "Could not extract #{File.basename(zip_path)} into #{destination}: #{e.message}"
      end
    end

    # @return [String, nil] the reader file that loaded without defining
    #   what extraction needs, or nil when the reader is complete
    def undefined_archive_reader
      return 'lib/archive.rb' unless defined?(Archive::Error) && Archive.respond_to?(:extract_zip)
      return nil if defined?(Archive::Zip) && Archive::Zip.respond_to?(:extract)

      zip = File.expand_path('archive/zip.rb', __dir__)
      $LOADED_FEATURES.include?(zip) ? 'lib/archive/zip.rb' : 'lib/archive.rb'
    end

    # @param error [Exception] raised while loading a library
    # @param default [String] what to name when +error+ carries no path
    # @return [String] the file +error+ could not load, relative to the
    #   directory above lib/ when it lies inside it (lib/archive.rb)
    def library_path(error, default = 'a recovery library')
      path = error.path if error.respond_to?(:path)
      # An error raised while a reader file loads may carry no path. An
      # error from the loader itself, such as an unknown encoding comment,
      # starts its message with the file's path; its backtrace only shows
      # the file that required it. A NameError, or an error from a gem the
      # file calls (fileutils, say), names the file in its backtrace, and
      # the reader frame closest to the error is the one wanted. Only reader
      # files count: otherwise this file's own require_relative would be
      # named.
      reader = %r{\A#{Regexp.escape(__dir__)}/(archive\.rb|archive/[^/]+\.rb)\z}
      candidates = [error.message[/\A(.+?\.rb):\d+:/, 1].to_s, *(error.backtrace_locations || []).map(&:path)]
      path ||= candidates.find { |candidate| candidate.match?(reader) }
      return default unless path

      path = "#{path}.rb" unless path.end_with?('.rb')
      top = "#{File.dirname(__dir__)}/"
      path.start_with?(top) ? path.delete_prefix(top) : path
    end

    # @param path [String]
    # @param expected [String]
    # @param label [String]
    # @return [void]
    def verify_file!(path, expected, label)
      raise Error, "#{label} is missing" unless File.file?(path)

      actual = "sha256:#{Digest::SHA256.file(path).hexdigest}"
      raise Error, "#{label} SHA-256 does not match its manifest" unless actual == expected
    end

    # @param value [Object]
    # @param label [String]
    # @return [void]
    def require_sha256!(value, label)
      raise Error, "#{label} SHA-256 is invalid" unless value.is_a?(String) && value.match?(SHA256_PATTERN)
    end

    # @param value [Object]
    # @param label [String]
    # @return [void]
    def require_filename!(value, label)
      unless value.is_a?(String) && value.match?(SAFE_FILENAME) && !value.empty?
        raise Error, "#{label} filename is unsafe"
      end
    end

    # @param value [Object]
    # @param label [String]
    # @return [URI::HTTPS] parsed, absolute HTTPS URI
    def parse_https_uri!(value, label)
      uri = URI.parse(value.to_s)
      raise Error, "#{label} must use HTTPS" unless uri.is_a?(URI::HTTPS) && uri.host && !uri.host.empty?

      uri
    rescue URI::InvalidURIError
      raise Error, "#{label} must be a valid HTTPS URL"
    end

    # @return [Hash] OpenURI options for bounded recovery transfers
    def http_open_options
      {
        'User-Agent' => 'Lich5 dependency recovery',
        open_timeout: HTTP_OPEN_TIMEOUT_SECONDS,
        read_timeout: HTTP_READ_TIMEOUT_SECONDS
      }
    end

    # @return [String] running Ruby major.minor version
    def ruby_abi
      RUBY_VERSION.split('.').first(2).join('.')
    end

    # Serializes writes across simultaneously started Lich processes.
    # @yield installation work
    # @return [Object]
    def with_install_lock
      lock = open_install_lock
      begin
        lock.flock(File::LOCK_EX)
        yield
      ensure
        lock.flock(File::LOCK_UN)
        lock.close
      end
    rescue Errno::EACCES, Errno::EROFS => e
      raise Error, "Cannot write Ruby runtime gem directory #{@gem_home}: #{e.message}"
    end

    # Opens (creating it if needed) the lock file in the gem home. A gem home
    # that refuses this is reported like the preflight's refusals, since it
    # is the first write a repair makes; often no lock file exists yet.
    # Errors raised while the lock is held keep #with_install_lock's message.
    # @return [File]
    # @raise [GemHomeNotWritableError] if the lock file cannot be opened for writing
    def open_install_lock
      FileUtils.mkdir_p(@gem_home)
      lock_path = File.join(@gem_home, LOCK_FILENAME)
      File.open(lock_path, File::RDWR | File::CREAT, 0o600)
    rescue Errno::EACCES, Errno::EPERM, Errno::EROFS => e
      denied = lock_path && File.exist?(lock_path) ? lock_path : nearest_existing_dir(@gem_home)
      raise GemHomeNotWritableError, denied_dir_message(denied, e)
    end

    # Uses Lich's own temp directory rather than the platform AppData/system
    # temp area. Normal recoveries and failures clean up their workspace; a
    # restart-required native suite retains it only until its helper completes.
    # @yieldparam work_dir [String] per-recovery temporary workspace
    # @return [Object]
    def with_recovery_workspace
      if File.exist?(@temp_dir)
        raise Error, "Recovery workspace path is not a directory: #{@temp_dir}" unless Dir.exist?(@temp_dir)
      else
        FileUtils.mkdir_p(@temp_dir)
      end
      work_dir = Dir.mktmpdir('lich-gem-recovery-', @temp_dir)
      result = yield work_dir
      result
    rescue Errno::EACCES, Errno::EROFS => e
      raise Error, "Cannot create recovery workspace in #{@temp_dir}: #{e.message}"
    ensure
      # A detached native-suite helper still needs its verified packages after
      # this process exits. Every other recovery, including failures, removes
      # its workspace before returning to the user.
      if defined?(work_dir) && work_dir && Dir.exist?(work_dir) &&
         !(defined?(result) && result.respond_to?(:restart_required) && result.restart_required)
        cleanup_workspace(work_dir)
      end
    end

    # Makes a successful local installation visible to Bundler and RubyGems in
    # this process. A restart is still the cleanest recovery for extensions
    # already partially loaded by a third-party require.
    # @return [void]
    def refresh_rubygems!
      Gem::Specification.reset
      Gem.clear_paths
      Bundler.reset! if defined?(Bundler)
    end
  end
end
