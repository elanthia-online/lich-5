# frozen_string_literal: true

require 'fileutils'
require_relative 'script_death'

module Lich
  module Common
    # Per-script debug log writer.
    #
    # Scripts opt in with +Script.current.debug_log = true+ and push their own
    # breadcrumbs with +Script.current.debug_msg("...")+. While a log is open the
    # script's file also receives the data channels Script already fans out (see
    # {Script.new_downstream_xml}, {Script.new_upstream} and
    # {Script.new_script_output}), so a script no longer needs to register its own
    # Up/DownstreamHooks or run capture threads to get a transcript.
    #
    # The stripped downstream stream ({Script.new_downstream}) is deliberately not
    # captured: it is derived from the same server payload the raw XML channel
    # already records, so logging both would put every game line in the file
    # twice.
    #
    # Files land at:
    #   LOG_DIR/debug/<game>-<character>/<script>/<YYYYmmdd-HHMMSS>-<NNN>.log
    #
    # Each run starts a new file, so runs are never concatenated, and a run
    # moves on to a new file every {lines_per_file} lines (100,000 by default,
    # about an hour of a hunt's raw XML, about 23 MB), with a line at the end of
    # one file and the start of the next naming the other. Old files are pruned
    # whenever a file is opened, to {retained_files} per script directory, so a
    # directory is bounded by lines as well as by count. Retention here is
    # script-level and self-contained: Lich's own debug logging and its
    # retention preference are a separate concern and are not involved.
    #
    # There is deliberately no writer thread. Writes go to a buffered append
    # handle, which makes the common case a userspace copy rather than a
    # syscall, and means the kill path (which reaps a script's worker threads
    # before its at_exit handlers run) has nothing to reap and no queued tail to
    # lose. Stream channels are flushed at each game prompt and on a line/time
    # threshold; a script's own {#write} messages and typed commands are
    # flushed immediately, since those are the breadcrumbs someone is usually
    # tailing the file to read.
    #
    # Lines are written as bytes, exactly as they arrived (less a trailing line
    # break), with each line of a multi-line payload stamped and tagged on its
    # own.
    class ScriptDebugLog
      # Fixed-width channel tags, so a merged file stays greppable and columns
      # line up. MSG is a script's own debug_msg output.
      CHANNELS = {
        :downstream_xml => 'XML ',
        :upstream       => 'YOU ',
        :script_output  => 'OUT ',
        :message        => 'MSG '
      }.freeze

      # Matches a per-run filename: a second-resolution timestamp followed by a
      # zero-padded sequence number (see {__open_unique_file}), so two runs in
      # the same second still sort newest-last alongside each other and
      # {__prune} can order runs by name alone.
      RUN_FILENAME_PATTERN = /\A(\d{8}-\d{6})-(\d{3,})\.log\z/

      # Buffered stream lines are flushed once this many are pending.
      FLUSH_LINE_THRESHOLD = 64

      # ...or when a line arrives this many seconds after the last flush.
      FLUSH_IDLE_SECONDS = 1.0

      # ...or with the game's prompt, which ends every burst of server output.
      # There is no timer thread, so the threshold above only fires when a
      # later line arrives; flushing at the prompt is what puts the end of a
      # burst on disk when the game then goes quiet (often the moment someone
      # is debugging).
      FLUSH_ON = '<prompt'

      # The prefix a GSL front end (Wizard, Stormfront, Wrayth) puts on every
      # typed command (see main.rb's client thread); dropped from +YOU+ lines.
      CLIENT_COMMAND_PREFIX = '<c>'

      # Files kept per script directory, unless overridden via
      # ScriptDebugLog.retained_files=. Script-level retention only; Lich's own
      # debug log retention is a separate concern and is not consulted.
      DEFAULT_RETAINED_FILES = 50

      # Lines written to one file before the run moves on to a new one, unless
      # overridden via ScriptDebugLog.lines_per_file=. Raw XML runs about
      # 90,000 lines an hour of hunting at about 230 bytes a line (stamp and tag
      # included), so a file is about an hour and about 23 MB, and a script
      # directory at {DEFAULT_RETAINED_FILES} tops out near 1.2 GB.
      DEFAULT_LINES_PER_FILE = 100_000

      # Keyed by identity: the registry is scoped to specific live Script
      # objects, and compare_by_identity says so without hashing object_ids.
      @registry = {}.compare_by_identity
      @snapshot = [].freeze
      @registry_mutex = Mutex.new

      class << self
        # Whether any script currently has a debug log open. Read without a lock
        # so the fan-out call sites pay a single comparison when nobody is
        # debugging, which is the overwhelmingly common case.
        #
        # @return [Boolean]
        def active?
          !@snapshot.empty?
        end

        # Opens a log for +script+, or returns the one already open. Idempotent,
        # so a script may set +debug_log = true+ more than once harmlessly.
        #
        # @param script [Script] the script to log for
        # @return [ScriptDebugLog, nil] the writer, or nil if it could not open
        def open_for(script)
          return nil unless script

          existing = @registry_mutex.synchronize { @registry[script] }
          # A writer a write failure closed is replaced, so setting
          # debug_log = true again after fixing the cause (disk full, a
          # permission) opens a new file instead of silently staying off.
          return existing if existing&.open?

          begin
            writer = new(script)
          rescue StandardError => e
            __report("could not open debug log for #{script.name}: #{e}")
            return nil
          end

          @registry_mutex.synchronize do
            current = @registry[script]
            if current&.open?
              writer.close
              current
            else
              @registry[script] = writer
              __refresh_snapshot_locked
              writer
            end
          end
        end

        # Flushes, closes and deregisters +script+'s log, if it has one.
        #
        # @param script [Script] the script whose log should be closed
        # @return [ScriptDebugLog, nil] the closed writer, if there was one
        def close_for(script)
          return nil unless script

          writer = @registry_mutex.synchronize do
            removed = @registry.delete(script)
            __refresh_snapshot_locked if removed
            removed
          end
          writer&.close
          writer
        end

        # The open writer for +script+, if any.
        #
        # @param script [Script]
        # @return [ScriptDebugLog, nil]
        def for(script)
          return nil unless script

          @registry_mutex.synchronize { @registry[script] }
        end

        # Writes +line+ to every open log. Called from the Script fan-out
        # methods, already guarded by {active?}.
        #
        # @param channel [Symbol] a key of {CHANNELS}
        # @param line [String] the payload
        # @return [void]
        def broadcast(channel, line)
          @snapshot.each { |writer| writer.write(channel, line) }
          nil
        end

        # Closes every open log. A bulk safety net for specs (each log is
        # otherwise closed individually via the {ScriptDeath} handler below,
        # which normal shutdown always routes through since Lich kills every
        # running script before exit) -- not called during normal operation.
        #
        # @return [void]
        def close_all
          writers = @registry_mutex.synchronize do
            open_writers = @registry.values
            @registry = {}.compare_by_identity
            __refresh_snapshot_locked
            open_writers
          end
          writers.each(&:close)
          nil
        end

        # The directory this script's logs are written to, whether or not one is
        # currently open. Lets a script tell the user where transcripts will land
        # without having to know the layout itself.
        #
        # @param script [Script]
        # @return [String, nil] the directory, or nil without a script
        def directory_for(script)
          return nil unless script

          __directory_for(script.name.to_s)
        end

        # Number of files to keep per script directory, counting every file of
        # every run (a long run spans several, see {lines_per_file}).
        #
        # Deliberately independent of Lich's own debug log retention: that
        # setting governs Lich's internal/API logging, and a user tuning it
        # should not silently change how many script transcripts are kept.
        #
        # @return [Integer]
        def retained_files
          limit = (@retained_files || DEFAULT_RETAINED_FILES).to_i
          limit > 0 ? limit : DEFAULT_RETAINED_FILES
        end

        # Overrides how many files to keep per script directory, for the life
        # of this process. Not persisted; nil restores {DEFAULT_RETAINED_FILES}.
        #
        # @param limit [Integer, nil] files to keep, or nil for the default
        # @return [Integer, nil] the value assigned (Ruby setter semantics)
        def retained_files=(limit)
          @retained_files = limit.nil? ? nil : limit.to_i
        end

        # Lines written to one file before a run moves on to a new one.
        #
        # @return [Integer]
        def lines_per_file
          limit = (@lines_per_file || DEFAULT_LINES_PER_FILE).to_i
          limit > 0 ? limit : DEFAULT_LINES_PER_FILE
        end

        # Overrides {lines_per_file} for the life of this process. Not
        # persisted; nil restores {DEFAULT_LINES_PER_FILE}. Takes effect at
        # each open writer's next line.
        #
        # @param limit [Integer, nil] lines per file, or nil for the default
        # @return [Integer, nil] the value assigned (Ruby setter semantics)
        def lines_per_file=(limit)
          @lines_per_file = limit.nil? ? nil : limit.to_i
        end

        # Rebuilds the lock-free read snapshot. Caller must hold the mutex.
        #
        # @return [void]
        def __refresh_snapshot_locked
          @snapshot = @registry.values.freeze
          nil
        end
        private :__refresh_snapshot_locked

        # Paths of every registered writer's file, so {__prune} never deletes
        # a file still being written (a force-started second instance of the
        # same script shares its directory).
        #
        # @return [Array<String>]
        def __open_paths
          @snapshot.map(&:path)
        end
        private :__open_paths

        # Surfaces a writer problem without raising into the game stream.
        #
        # @param message [String]
        # @return [void]
        def __report(message)
          text = "--- Lich: ScriptDebugLog: #{message}"
          Lich.log(text) if defined?(Lich) && Lich.respond_to?(:log)
          respond(text) if respond_to?(:respond, true)
          nil
        rescue StandardError
          nil
        end
      end

      # @return [String] absolute path of the file being written
      attr_reader :path

      # @return [String] the owning script's name
      attr_reader :script_name

      # @param script [Script] the script this log belongs to
      def initialize(script)
        @script_name = script.name.to_s
        @mutex = Mutex.new
        @pending = 0
        @lines = 0
        @part = 1
        @last_flush = Process.clock_gettime(Process::CLOCK_MONOTONIC)

        directory = self.class.__send__(:__directory_for, @script_name)
        FileUtils.mkdir_p(directory)
        self.class.__send__(:__prune, directory)

        @path, @io = self.class.__send__(:__open_unique_file, directory)
        __write_header(script)
      end

      # Appends one line. Never raises into the caller; an IO failure closes the
      # log and reports once.
      #
      # @param channel [Symbol] a key of {CHANNELS}
      # @param line [String] the payload
      # @return [void]
      def write(channel, line)
        return if line.nil? || @io.nil?

        # Bytes, not characters: a script can hand debug_msg a String tagged
        # UTF-8 whose bytes are not UTF-8 (File.read of a cp1252 file), and a
        # regexp on such a String raises, which would close the log. The bytes
        # are written as they came.
        text = line.to_s.b.sub(/[\r\n]+\z/, '')
        text = text.delete_prefix(CLIENT_COMMAND_PREFIX) if channel == :upstream
        return if text.empty?

        tag = CHANNELS.fetch(channel, CHANNELS[:message])
        prefix = "[#{Time.now.strftime('%Y-%m-%d %H:%M:%S.%L')}] #{tag} "
        # One stamped, tagged entry per line, so a multi-line message (a state
        # dump) stays greppable by tag.
        entry = text.split(/\r?\n/).map { |part| prefix + part }.join("\n")

        @mutex.synchronize do
          next if @io.nil?

          # Before the write, not after: a run that stops right at the limit
          # leaves no new file holding only its "continued from" line.
          __rollover if @lines >= self.class.lines_per_file
          @io.puts(entry)
          @lines += entry.count("\n") + 1
          @pending += 1
          if channel == :message || channel == :upstream || text.include?(FLUSH_ON)
            @io.flush
            @pending = 0
            @last_flush = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          else
            __flush_if_due
          end
        end
        nil
      rescue StandardError => e
        __disable(e)
      end

      # Whether this writer still has an open handle.
      #
      # @return [Boolean]
      def open?
        @mutex.synchronize { !@io.nil? }
      end

      # Forces buffered stream lines to disk. {#write} already flushes +:message+
      # entries immediately; this is for callers that want the batched channels
      # on disk at a known point.
      #
      # @return [void]
      def flush
        @mutex.synchronize do
          next if @io.nil?

          @io.flush
          @pending = 0
          @last_flush = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        end
        nil
      rescue StandardError => e
        __disable(e)
      end

      # Flushes and closes. Safe to call more than once.
      #
      # @return [void]
      def close
        @mutex.synchronize do
          next if @io.nil?

          begin
            @io.puts("[#{Time.now.strftime('%Y-%m-%d %H:%M:%S.%L')}] #{CHANNELS[:message]} debug log closed")
            @io.flush
          rescue StandardError
            nil
          ensure
            begin
              @io.close
            rescue StandardError
              nil
            end
            @io = nil
            @pending = 0
          end
        end
        nil
      end

      private

      # Writes the run header. Values are looked up defensively so an early
      # open (or a spec) cannot fail the whole log.
      #
      # @param script [Script]
      # @return [void]
      def __write_header(script)
        details = []
        details << "script: #{@script_name}"
        details << "version: #{LICH_VERSION}" if defined?(LICH_VERSION)
        details << "game: #{XMLData.game}" if defined?(XMLData) && XMLData.respond_to?(:game)
        details << "character: #{XMLData.name}" if defined?(XMLData) && XMLData.respond_to?(:name)
        args = script.vars[0] if script.respond_to?(:vars) && script.vars.is_a?(Array)
        details << "args: #{args}" unless args.nil? || args.to_s.empty?
        write(:message, "debug log opened (#{details.join(' | ')})")
      rescue StandardError
        nil
      end

      # Flushes when the pending-line or elapsed-time threshold is reached.
      # Caller must hold the mutex.
      #
      # @return [void]
      def __flush_if_due
        now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        return if @pending < FLUSH_LINE_THRESHOLD && (now - @last_flush) < FLUSH_IDLE_SECONDS

        @io.flush
        @pending = 0
        @last_flush = now
        nil
      end

      # Moves the run on to a new file once this one holds {lines_per_file}
      # lines, just before the next line is written. The new file is opened first, so each file can name the other:
      # the old one ends with "continued in <next>", and the new one starts
      # with "continued from <previous>". Then the directory is pruned with no
      # room reserved, since the new file already counts. Caller must hold the
      # mutex.
      #
      # @return [void]
      def __rollover
        old_path = @path
        directory = File.dirname(old_path)
        new_path, new_io = self.class.__send__(:__open_unique_file, directory)
        @io.puts("#{__stamp} #{CHANNELS[:message]} debug log continued in #{File.basename(new_path)}")
        @io.close
        @path = new_path
        @io = new_io
        @part += 1
        self.class.__send__(:__prune, directory, reserve: 0)
        @io.puts("#{__stamp} #{CHANNELS[:message]} debug log continued from #{File.basename(old_path)} " \
                 "(script: #{@script_name} | part #{@part})")
        @io.flush
        @lines = 1
        @pending = 0
        @last_flush = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        nil
      end

      # @return [String] the bracketed timestamp every line starts with
      def __stamp
        "[#{Time.now.strftime('%Y-%m-%d %H:%M:%S.%L')}]"
      end

      # Closes the handle after a write failure so one bad file cannot spam the
      # game stream on every subsequent line.
      #
      # @param error [StandardError]
      # @return [void]
      def __disable(error)
        @mutex.synchronize do
          begin
            @io&.close
          rescue StandardError
            nil
          end
          @io = nil
        end
        self.class.__send__(:__report, "write failed for #{@script_name}, log closed: #{error}")
        nil
      end

      class << self
        private

        # Builds the per-script directory, sanitising the script name the same
        # way Script.db/Script.open_file do for path segments.
        #
        # @param script_name [String]
        # @return [String]
        def __directory_for(script_name)
          character = if defined?(XMLData) && XMLData.respond_to?(:game) && XMLData.respond_to?(:name)
                        "#{XMLData.game}-#{XMLData.name}"
                      else
                        'unknown'
                      end
          File.join(LOG_DIR, 'debug', __safe_segment(character), __safe_segment(script_name))
        end

        # @param value [String]
        # @return [String] a single path segment safe on all platforms
        def __safe_segment(value)
          segment = value.to_s.gsub(%r{[/\\:*?"<>|\s]+}, '_')
          segment.empty? ? 'unknown' : segment
        end

        # Keeps the newest {retained_files} logs in +directory+, less +reserve+
        # for files about to be opened. Filenames sort newest-last
        # lexicographically -- see {RUN_FILENAME_PATTERN}. A file a registered
        # writer has open is never deleted.
        #
        # @param directory [String]
        # @param reserve [Integer] room to leave for files not yet created
        # @return [void]
        def __prune(directory, reserve: 1)
          keep = [retained_files - reserve, 0].max
          open_names = __open_paths.select { |path| File.dirname(path) == directory }.map { |path| File.basename(path) }
          existing = Dir.children(directory).select { |name| name.match?(RUN_FILENAME_PATTERN) }
          return if existing.length <= keep

          (existing.sort.reverse[keep..-1].to_a - open_names).each do |name|
            File.delete(File.join(directory, name))
          rescue StandardError
            nil
          end
          nil
        rescue StandardError
          nil
        end

        # Opens a brand-new file for this run. The timestamp alone only has
        # second resolution, so a zero-padded sequence number disambiguates a
        # same-second collision (e.g. closing and immediately reopening a
        # script's log) instead of silently appending to the prior run's file.
        # The sequence starts above every same-second file already there, so a
        # run {__prune} just made room for never takes a lower number than
        # (and so never sorts before) a run it kept.
        # +File::EXCL+ makes the existence check and the create atomic, so two
        # writers racing to open the same script's log (see {open_for}'s
        # double-checked locking) cannot both win the same name.
        #
        # @param directory [String]
        # @return [Array(String, File)] the path and the opened handle
        def __open_unique_file(directory)
          base = Time.now.strftime('%Y%m%d-%H%M%S')
          sequence = Dir.children(directory).filter_map do |name|
            match = RUN_FILENAME_PATTERN.match(name)
            match[2].to_i + 1 if match && match[1] == base
          end.max || 0
          loop do
            path = File.join(directory, format('%<base>s-%<sequence>03d.log', base: base, sequence: sequence))
            begin
              return [path, File.open(path, File::WRONLY | File::CREAT | File::EXCL | File::BINARY)]
            rescue Errno::EEXIST
              sequence += 1
            end
          end
        end
      end

      # Close a script's log as part of normal script teardown. Registered here
      # rather than in Script#kill, mirroring how the hook registries attach
      # their own cleanup (see UpstreamHook). ScriptDeath handlers run after a
      # script's at_exit procs, so anything a before_dying block logs is still
      # captured before the flush.
      ScriptDeath.on_death { |script| close_for(script) }
    end
  end
end
