# Generated during infomon separation 230305
# script bindings are convoluted, but don't change them without testing if:
#    class methods such as Script.start and ExecScript.start become accessible without specifying the class name (which is just a syptom of a problem that will break scripts)
#    local variables become shared between scripts
#    local variable 'file' is shared between scripts, even though other local variables aren't
#    defined methods are instantly inaccessible
# also, don't put 'untrusted' in the name of the untrusted binding; it shows up in error messages and makes people think the error is caused by not trusting the script
#

require 'monitor'
require 'weakref'
require_relative 'script_death'
require_relative 'script_list_feed'
require_relative 'script_execution_guard'
require_relative 'script_scope'

module Lich
  module Common
    # module Gemstone
    class Scripting
      # Activates the GTK-free compatibility boundary and creates a fresh label-script binding.
      # @return [Binding] isolated locals/receiver within the shared lexical script scope
      def script
        ScriptScope.activate!
        ScriptScope.untrusted_binding
      end
    end

    def _script
      Proc.new {}.binding
    end

    TRUSTED_SCRIPT_BINDING = proc do
      ScriptScope.activate!
      ScriptScope.script_binding
    end

    class Script
      VALID_KILL_CONTEXTS = [:runtime, :shutdown].freeze
      CHILD_MUTEX_INITIALIZER = Mutex.new
      CHILD_RELATIONSHIP_MUTEX = Mutex.new
      LIFECYCLE_MUTEX_INITIALIZER = Mutex.new
      CHILD_JOIN_TIMEOUT = 1.0
      LIBRARY_RELOAD_TIMEOUT = 1.0
      RAW_THREAD_GROUP_ADD = ThreadGroup.instance_method(:add)
      RAW_THREAD_GROUP_LIST = ThreadGroup.instance_method(:list)
      RAW_THREAD_GROUP_ENCLOSE = ThreadGroup.instance_method(:enclose)
      RAW_THREAD_GROUP_ENCLOSED = ThreadGroup.instance_method(:enclosed?)
      JOIN_WAIT_INTERVAL = 0.05
      CLEANUP_SCRIPT_THREAD_KEY = :lich_cleanup_script
      EXECUTION_GUARD_MUTEX_INITIALIZER = Mutex.new
      EXECUTION_GUARD_POLL_INTERVAL = 0.05
      # Script instances expose cooperative execution guard scopes/checkpoints.
      EXECUTION_GUARD_PROTOCOL = 1
      # Named-script starts accept a policy installed before the worker runs.
      START_EXECUTION_GUARD_PROTOCOL = 1
      # Guards can explicitly prohibit native script starts by their workers.
      SCRIPT_START_RESTRICTION_PROTOCOL = 1

      # Nested lock order:
      #   startup -> registry -> per-script lifecycle -> child relationship
      # Child adoption takes the parent's child-list lock before the child's
      # registry/lifecycle locks. Child launch reservations avoid holding that
      # lock across startup. Finalization releases the relationship lock before
      # taking a parent's child-list lock. Library coordination releases its
      # mutex before starting or joining a script. Registry and lifecycle locks
      # are never held while invoking script code or cleanup callbacks.
      # A script's pause monitor (Script#pause, #unpause, child adoption and
      # removal) is taken before its child-list lock, and a parent's before
      # its children's. A dying child's kill and finalization locks may be
      # held when its parent's monitor is taken (Script#kill cleanup ->
      # __finalize_stop -> parent.unregister_child), so nothing under a pause
      # monitor may kill or finalize a script.

      module ThreadGroupHandle
        def __attach_script(script)
          @script = script
          self
        end
        private :__attach_script

        def add(thread)
          unless thread.is_a?(Thread)
            raise TypeError, "wrong argument type #{thread.class} (expected VM/thread)"
          end

          accepted = @script.__send__(:__register_worker, thread)
          raise ThreadError, 'cannot add a worker to a stopping script' unless accepted

          self
        end

        def list
          @script.__send__(:__public_worker_threads)
        end

        def enclose
          @script.__send__(:__enclose_worker_group)
          self
        end

        def enclosed?
          @script.__send__(:__worker_group_enclosed?)
        end
      end

      @@elevated_script_start = proc { |args, parent = nil|
        if args.empty?
          # fixme: error
          next nil
        elsif args[0].is_a?(String)
          script_name = args[0]
          if args[1]
            if args[1].is_a?(String)
              script_args = args[1]
              if args[2]
                if args[2].is_a?(Hash)
                  options = args[2]
                else
                  # fixme: error
                  next nil
                end
              end
            elsif args[1].is_a?(Hash)
              options = args[1]
              script_args = (options[:args] || String.new)
            else
              # fixme: error
              next nil
            end
          else
            options = Hash.new
          end
        elsif args[0].is_a?(Hash)
          options = args[0]
          if options[:name]
            script_name = options[:name]
          else
            # fixme: error
            next nil
          end
          script_args = (options[:args] || String.new)
        end

        options ||= {}
        allow_script_starts = options.fetch(:allow_script_starts, true)
        unless allow_script_starts.equal?(true) || allow_script_starts.equal?(false)
          raise ArgumentError, 'allow_script_starts must be true or false'
        end
        if !allow_script_starts && options[:execution_guard].nil?
          raise ArgumentError, 'restricting script starts requires an execution guard'
        end
        unless options[:execution_guard].nil?
          startup_guard = ScriptExecutionGuard.new(options[:execution_guard], :allow_script_starts => allow_script_starts)
        end

        # fixme: look in wizard script directory
        # Resolve via the shared resolver so script discovery stays identical
        # everywhere (custom/ root, custom/<subdir>/, then SCRIPT_DIR root).
        file_name = __find_script_file(script_name)
        if file_name.nil?
          respond "--- Lich: could not find script '#{script_name}' in directory #{SCRIPT_DIR} or #{SCRIPT_DIR}/custom"
          next nil
        end
        registry_name = __script_registry_name(file_name)
        script_name = file_name.sub(/\.(?:lic|rb|cmd|wiz)(?:\.(?:gz|Z))?\z/i, '')
        startup_reservation = Object.new
        begin
          startup_status = __begin_start(startup_reservation, registry_name, :force => options[:force] == true)
          if startup_status == :shutdown
            respond "--- Lich: cannot start #{registry_name} while shutting down."
            next nil
          elsif startup_status == :duplicate
            respond "--- Lich: #{script_name} is already running (use #{$clean_lich_char}force [scriptname] if desired)."
            next nil
          end

          begin
            if file_name =~ /\.(?:cmd|wiz)(?:\.gz)?$/i
              trusted = false
              script_obj = WizardScript.new(File.join(SCRIPT_DIR, file_name), script_args, false)
            else
              script_obj = Script.new(:file => File.join(SCRIPT_DIR, file_name), :args => script_args, :quiet => options[:quiet], :publish => false)
              trusted = script_obj.labels.length <= 1
            end
            if trusted
              script_binding = TRUSTED_SCRIPT_BINDING.call
            else
              script_binding = Scripting.new.script
            end
          rescue ScriptScope::ScopeActivationError => error
            # The recorded activation failure, raised again for every start. The
            # debug log keeps it when no frontend shows script output.
            message = "--- Lich: cannot start #{registry_name}: #{error.message}"
            respond message
            Lich.log "error: #{message}"
            next nil
          rescue
            respond "--- Lich: error: #{$!}\n\t#{$!.backtrace.join("\n\t")}"
            next nil
          end
          unless script_obj
            respond "--- Lich: error: failed to start script (#{script_name})"
            next nil
          end
          script_obj.quiet = true if options[:quiet]

          start_gate = Queue.new
          setup_complete = false
          launcher_thread = Thread.current
          gate_release_failed = false
          begin
            script_obj.__send__(:__install_startup_execution_guard, startup_guard) if startup_guard
            new_thread = Thread.new {
              begin
                next unless Script.__send__(:__await_thread_gate, start_gate, launcher_thread, false)

                script = script_obj
                if Script.current
                  eval('script = Script.current', script_binding, script.name)
                  Thread.current.priority = 1
                  respond("--- Lich: #{script.custom? ? 'custom/' : ''}#{script.name} active.") unless script.quiet || script.exit_error
                  begin
                    Script.__send__(
                      :__execute,
                      script,
                      :on_error       => proc { |error| Script.__send__(:__report_script_error, script, error, :untrusted => !trusted) },
                      :propagate_jump => true
                    ) do
                      if trusted
                        eval(script.labels[script.current_label].to_s, script_binding, script.name)
                      else
                        while (script = Script.current) and script.current_label
                          proc { foo = script.labels[script.current_label]; eval(foo, script_binding, script.name, 1) }.call
                          Script.current.get_next_label
                        end
                      end
                    end
                  rescue JumpError => error
                    if error == JUMP
                      retry if Script.current.get_next_label != JUMP_ERROR
                      respond "--- label error: `#{Script.current.jump_label}' was not found, and no `LabelError' label was found!"
                      respond error.backtrace.first
                      Lich.log "label error: `#{Script.current.jump_label}' was not found, and no `LabelError' label was found!\n\t#{error.backtrace.join("\n\t")}"
                      script.__send__(:__record_exit_error, JUMP_ERROR)
                    else
                      script.__send__(:__record_exit_error, error)
                      Script.__send__(:__report_script_error, script, error, :untrusted => !trusted)
                    end
                  end
                else
                  respond '--- error: out of cheese'
                end
              rescue ScriptExecutionGuard::Interrupted => error
                # The initial Script.current pause checkpoint runs before the
                # ordinary script-body error handler. Preserve its denial as a
                # failed child result, not an unreported thread exception.
                script_obj.__send__(:__record_exit_error, error)
                Script.__send__(:__report_script_error, script_obj, error, :untrusted => !trusted)
              ensure
                Script.__send__(:__await_ui_linger, script_obj)
                script_obj.kill if script_obj.running? && !script_obj.stopping?
              end
            }
            script_obj.__send__(:__attach_startup_worker, new_thread)
            next nil if parent && !parent.__send__(:__adopt_child, script_obj)

            script_obj.__send__(:__publish, true)
            setup_complete = true
          ensure
            # Holds off Thread#raise, not Thread#kill. If a kill of the
            # launcher stops this block early, the worker finds the launcher
            # dead at its gate and exits; its own ensure kills the script if it
            # was published, and the outer ensure releases the reservation. A
            # child left adopted but unpublished costs the dying parent one
            # CHILD_JOIN_TIMEOUT wait. Exception, not Object: nothing here
            # needs protecting from a kill.
            Thread.handle_interrupt(Exception => :never) do
              begin
                start_gate << setup_complete
              rescue Exception # rubocop:disable Lint/RescueException
                gate_release_failed = true
                raise
              ensure
                unless setup_complete && !gate_release_failed
                  new_thread&.kill
                  new_thread&.join
                  parent.unregister_child(script_obj) if parent
                  script_obj.__send__(:__discard_startup)
                end
              end
            end
          end
          script_obj
        ensure
          __finish_start(startup_reservation, setup_complete ? script_obj : nil)
        end
      }
      @@elevated_exists = proc { |script_name|
        if script_name =~ /\\|\//
          nil
        elsif script_name =~ /\.(?:lic|lich|rb|cmd|wiz)(?:\.gz)?$/i
          File.exist?(File.join(SCRIPT_DIR, script_name)) || File.exist?(File.join(SCRIPT_DIR, "custom", script_name))
        else
          __script_file_exists?(script_name)
        end
      }
      @@elevated_log = proc { |data|
        if (script = Script.current)
          if script.name =~ /\\|\//
            nil
          else
            begin
              Dir.mkdir(LOG_DIR) unless File.exist?(LOG_DIR)
              File.open(File.join(LOG_DIR, "#{script.name}.log"), 'a') { |f| f.puts data }
              true
            rescue
              respond "--- Lich: error: Script.log: #{$!}"
              false
            end
          end
        else
          respond '--- error: Script.log: unable to identify calling script'
          false
        end
      }
      @@elevated_db = proc {
        if (script = Script.current)
          if script.name =~ /^lich$/i
            respond '--- error: Script.db cannot be used by a script named lich'
            nil
          elsif script.is_a?(ExecScript)
            respond '--- error: Script.db cannot be used by exec scripts'
            nil
          else
            Lich.open_sqlite_db(File.join(DATA_DIR, "#{script.name.gsub(/\/|\\/, '_')}.db3"))
          end
        else
          respond '--- error: Script.db called by an unknown script'
          nil
        end
      }
      @@elevated_open_file = proc { |ext, mode, _block|
        if (script = Script.current)
          if script.name =~ /^lich$/i
            respond '--- error: Script.open_file cannot be used by a script named lich'
            nil
          elsif script.name =~ /^entry$/i
            respond '--- error: Script.open_file cannot be used by a script named entry'
            nil
          elsif script.is_a?(ExecScript)
            respond '--- error: Script.open_file cannot be used by exec scripts'
            nil
          elsif ext.downcase == 'db3'
            Lich.open_sqlite_db(File.join(DATA_DIR, "#{script.name.gsub(/\/|\\/, '_')}.db3"))
            # fixme: block gets elevated... why?
            #         elsif block
            #            File.open("#{DATA_DIR}/#{script.name.gsub(/\/|\\/, '_')}.#{ext.gsub(/\/|\\/, '_')}", mode, &block)
          else
            File.open(File.join(DATA_DIR, "#{script.name.gsub(/\/|\\/, '_')}.#{ext.gsub(/\/|\\/, '_')}"), mode)
          end
        else
          respond '--- error: Script.open_file called by an unknown script'
          nil
        end
      }
      @@running = Array.new
      @@stopping = Array.new
      @@startup_mutex = Mutex.new
      @@startup_condition = ConditionVariable.new
      @@registry_mutex = Mutex.new
      @@startup_reservations = {}
      @@startup_generation = 0
      @@completed_named_starts = {}
      @@completed_start_waiters = {}
      @@shutdown_started = false
      @@library_mutex = Mutex.new
      @@loaded_libraries = Set.new
      @@loaded_library_owners = {}
      @@loading_libraries = {}
      @@reloading_libraries = {}
      @@library_waits = {}
      @@kill_metrics_mutex = Mutex.new
      @@kill_metrics = {
        :minute            => nil,
        :runtime_stops     => 0,
        :duration_total_ms => 0.0,
        :duration_max_ms   => 0.0,
        :failures          => 0
      }

      attr_reader :name, :vars, :safe, :file_name, :label_order, :at_exit_procs, :exit_error
      attr_accessor :quiet, :no_echo, :jump_label, :current_label, :want_downstream, :want_downstream_xml, :want_upstream, :want_script_output, :paused, :silent, :no_pause_all, :no_kill_all, :downstream_buffer, :upstream_buffer, :unique_buffer, :die_with, :match_stack_labels, :match_stack_strings, :watchfor, :command_line, :ignore_pause, :killed_externally, :kill_source

      attr_reader :hidden

      # Hiding or unhiding (hide_me) moves a script in or out of ;list, so the
      # script list feed hears about it.
      def hidden=(value)
        @hidden = value
        ScriptListFeed.changed!
      end

      KILL_METRICS_FEATURE_FLAG = :script_kill_metrics
      CLEANUP_QUEUE_ENTRY_MARKER = Object.new.freeze
      private_constant :CLEANUP_QUEUE_ENTRY_MARKER

      class JumpError < StandardError; end
      class LibraryJoinTimeout < LoadError; end

      # Raised when a script cannot be started (shutdown in progress,
      # duplicate name, or launch failure).
      class StartError < StandardError; end

      # Raised when a supervised script outlives its timeout. The script has
      # already been torn down (kill_sync) by the time this raises.
      class TimeoutError < StandardError
        attr_reader :script

        def initialize(script)
          @script = script
          super("script timed out: #{script.name}")
        end
      end
      JUMP = JumpError.exception('JUMP')
      JUMP_ERROR = JumpError.exception('JUMP_ERROR')

      # Resolves a script name to the on-disk filename that backs it.
      #
      # This is the single resolver shared by {Script.start}, {Script.version},
      # and {Script.required_lich_version} so they can never diverge in which
      # files they can see. It searches the +custom/+ root, then each
      # +custom/<subdir>/+, then +SCRIPT_DIR+, matching (in order of
      # preference) an exact name match, a case-sensitive prefix match, then a
      # case-insensitive prefix match. Any supported extension (lic/rb/cmd/wiz),
      # optionally gzip/compress suffixed, is accepted. A leading
      # +/custom/...+ marker is retained on the returned value to signal where
      # the file lives relative to +SCRIPT_DIR+.
      #
      # The script name is matched literally; callers that want extensionless
      # matching (e.g. {Script.version}) strip the extension before calling.
      #
      # @param script_name [String] the script name to resolve
      # @return [String, nil] the resolved filename (possibly +/custom/<subdir>/+-prefixed), or nil when no file matches
      def Script.__find_script_file(script_name)
        escaped = Regexp.escape(script_name)
        custom_base = File.join(SCRIPT_DIR, "custom")
        custom_dirs = []
        if File.directory?(custom_base)
          custom_dirs << custom_base
          # Dir.glob with a trailing '/' matches directories only (via readdir
          # d_type), avoiding a File.directory? stat() per entry. Critical on
          # slower filesystems where each stat() costs ~5-10ms.
          custom_dirs.concat(Dir.glob(File.join(custom_base, "*/")).map { |p| p.chomp("/") }.sort)
        end
        file_list = custom_dirs.flat_map { |dir|
          prefix = dir.sub(SCRIPT_DIR, '')
          Dir.children(dir)
             .select { |f| f =~ /\.(lic|rb|cmd|wiz)(\.(gz|Z))?$/i }
             .sort_by { |fn| fn.sub(/\.[^.]+$/, '') }
             .map { |s| File.join(prefix, s) }
        } + Dir.children(SCRIPT_DIR).sort_by { |fn| fn.sub(/[.](lic|rb|cmd|wiz)$/, '') }
        file_list.find { |val| val =~ /^(?:\/custom\/(?:[^\/]+\/)?)?#{escaped}\.(?:lic|rb|cmd|wiz)(?:\.gz|\.Z)?$/i } ||
          file_list.find { |val| val =~ /^(?:\/custom\/(?:[^\/]+\/)?)?#{escaped}[^.]+\.(?i:lic|rb|cmd|wiz)(?:\.gz|\.Z)?$/ } ||
          file_list.find { |val| val =~ /^(?:\/custom\/(?:[^\/]+\/)?)?#{escaped}[^.]+\.(?:lic|rb|cmd|wiz)(?:\.gz|\.Z)?$/i }
      end
      private_class_method :__find_script_file

      # Exact existence check for a bare script name, used by Script.exists?.
      # Unlike __find_script_file (which Script.start uses) it never
      # prefix-matches, so dependency checks such as Script.exists?('map') stay
      # false when only mapdupes.lic is installed. Case follows the configured
      # filesystem: File.exist? delegates to the volume, so a case-insensitive
      # volume resolves a differently-cased name and a case-sensitive one does
      # not.
      # It looks in scripts/, custom/ and custom/<subdir>/, and keeps accepting
      # .lich, which Script.exists? has always accepted.
      #
      # @param script_name [String, nil] bare script name
      # @return [Boolean] whether a candidate path exists
      # @api private
      def Script.__script_file_exists?(script_name)
        custom_dir = File.join(SCRIPT_DIR, "custom")
        dirs = [SCRIPT_DIR, custom_dir]
        # A literal base keeps a configured scripts directory whose name
        # contains glob characters (--script-dir=scripts[1]) out of the
        # pattern; only the immediate child segment is a wildcard.
        dirs.concat(Dir.glob("*/", base: custom_dir).map { |entry| File.join(custom_dir, entry.chomp("/")) }.sort)
        extensions = %w[lic lich rb cmd wiz lic.gz rb.gz cmd.gz wiz.gz]
        dirs.any? { |dir| extensions.any? { |ext| File.exist?(File.join(dir, "#{script_name}.#{ext}")) } }
      end
      private_class_method :__script_file_exists?

      def Script.__script_registry_name(file_name)
        file_name
          .sub(%r{\A/custom/(?:[^/]+/)?}, '')
          .sub(/\.(?:lic|rb|cmd|wiz)(?:\.(?:gz|Z))?\z/i, '')
      end
      private_class_method :__script_registry_name

      # Extracts the leading header-comment lines from raw script source.
      #
      # A +=begin+/+=end+ block is preferred; absent that, the run of leading
      # +#+ comment lines (up to the first non-blank, non-comment line) is used.
      # This is the single source of truth for "the script's header" relied on
      # by {Script.version} and {Script.required_lich_version}.
      #
      # @param script_data [String] the full text of a script file
      # @return [Array<String>] the header comment lines (empty when none)
      def Script.__extract_header_comments(script_data)
        if script_data =~ /^=begin\r?\n?(.+?)^=end/m
          $1.split("\n")
        else
          comments = []
          script_data.split("\n").each { |line|
            if line =~ /^[\t\s]*#/
              comments.push(line)
            elsif line !~ /^[\t\s]*$/
              break
            end
          }
          comments
        end
      end
      private_class_method :__extract_header_comments

      # Reads a script file and returns its header comment lines, failing soft.
      #
      # Gzip-compressed scripts (.gz) are decompressed first, mirroring how
      # Script#initialize loads them; reading their bytes as text would
      # otherwise raise on the binary content. Header parsing must never raise
      # out of a startup version check, so a missing, unreadable, corrupt, or
      # non-text file is treated as "no header" (an empty list) rather than
      # propagating the error.
      #
      # @param file_path [String] absolute path to the script file
      # @return [Array<String>] the header comment lines, or [] when the file cannot be read or parsed
      def Script.__read_header_comments(file_path)
        data =
          if file_path =~ /\.gz$/i
            Zlib::GzipReader.open(file_path) { |f| f.read }
          else
            File.read(file_path)
          end
        __extract_header_comments(data)
      rescue SystemCallError, IOError, Zlib::Error, ArgumentError
        []
      end
      private_class_method :__read_header_comments

      # Resolves a script name to its header comment lines, or nil when not found.
      #
      # Centralizes the name -> file -> read sequence shared by {Script.version}
      # and {Script.required_lich_version}. Reading is fail-soft via
      # {Script.__read_header_comments}; a name that resolves to no file returns
      # nil, distinct from a found-but-headerless script, which returns [].
      #
      # @param script_name [String] the script name (with or without extension)
      # @return [Array<String>, nil] the header comment lines, or nil when no file matches
      def Script.__header_lines_for(script_name)
        file_name = __find_script_file(script_name.sub(/[.](lic|rb|cmd|wiz)$/, ''))
        file_name && __read_header_comments(File.join(SCRIPT_DIR, file_name))
      end
      private_class_method :__header_lines_for

      # Reads a script's declared +version:+ header.
      #
      # @param script_name [String] the script name (with or without extension)
      # @param script_version_required [String, nil] when given, a version to compare against
      # @return [Boolean] when +script_version_required+ is given, true if the script's version is *older* than required
      # @return [Gem::Version] when no required version is given, the script's parsed version (defaults to 0.0.0)
      # @return [nil] when the script file cannot be found
      def Script.version(script_name, script_version_required = nil)
        script_name = script_name.sub(/[.](lic|rb|cmd|wiz)$/, '')
        lines = __header_lines_for(script_name)
        if lines.nil?
          respond "--- Lich: could not find script '#{script_name}' in directory #{SCRIPT_DIR}"
          return nil
        end

        script_version = '0.0.0'
        lines.each do |line|
          if line =~ /^[\s\t#]*version:[\s\t]*([\w,\s\.\d]+)/i
            script_version = $1.sub(/\s\(.*?\)/, '').strip
          end
        end
        if script_version_required
          Gem::Version.new(script_version) < Gem::Version.new(script_version_required)
        else
          Gem::Version.new(script_version)
        end
      end

      # Reads the minimum Lich version a script declares it needs.
      #
      # Scripts advertise their floor with a +required: Lich <op> X.Y.Z+ line in
      # their header comments. All three operator forms found in the wild are
      # treated as the same "minimum version" floor:
      #
      #   required: Lich >= 5.15.0   # explicit minimum
      #   required: Lich > 5.0.1     # bare '>' (treated as a minimum, not strict)
      #   required: Lich 4.3.12      # no operator (older style)
      #
      # Only the dotted-numeric run is captured, so a stray suffix (e.g.
      # +5.0x+) yields +5.0+ rather than an unparseable string. This is the
      # single, canonical reader for the declaration, replacing the ad-hoc
      # +Script.list.find { ... }.inspect[...]+ idiom scripts have copy-pasted
      # (which only ever recognized the +>=+ form).
      #
      # When inspecting the calling script (the +script_name+ default), the
      # header is read straight from the running script's own +file_name+. This
      # avoids a lossy name->file round-trip: a running script stores only its
      # basename in +@name+, so a +custom/<subdir>/+ script could not otherwise
      # locate its own header - which would make the version guard fail open.
      #
      # @param script_name [String, nil] the script to inspect; when nil (the default), the currently running script is read directly
      # @return [String, nil] the declared minimum version (e.g. "5.15.0"), or nil when the script declares none or cannot be found
      def Script.required_lich_version(script_name = nil)
        lines =
          if script_name
            __header_lines_for(script_name)
          elsif (file_path = Script.current&.file_name)
            __read_header_comments(file_path)
          end
        lines && __required_lich_from_lines(lines)
      end

      # Reads the minimum Lich version declared in raw script source.
      #
      # Same parsing as {Script.required_lich_version}, but for content that is
      # not (yet) on disk, e.g. a script the updater has just downloaded.
      # Unparseable source fails open (nil), like every other header read.
      #
      # @param source [String] the full text of a script
      # @return [String, nil] the declared minimum version, or nil when none is declared
      def Script.required_lich_version_in(source)
        __required_lich_from_lines(__extract_header_comments(source.to_s))
      rescue ArgumentError
        nil
      end

      # Picks the +required:+ (or +requires:+) +Lich X.Y.Z+ floor out of header lines (last match wins).
      #
      # @param lines [Array<String>] header comment lines
      # @return [String, nil] the declared minimum version, or nil when none is declared
      def Script.__required_lich_from_lines(lines)
        required = nil
        lines.each do |line|
          required = $1.strip if line =~ /^[\s\t#]*require[sd]:[\s\t]*Lich[\s\t]*(?:>=?[\s\t]*)?([\d.]+)/i
        end
        required
      end
      private_class_method :__required_lich_from_lines

      # Safely parses a version string into a Gem::Version.
      #
      # Header data is author-supplied and may be malformed; a bad value must
      # never raise out of a version check and crash a script at startup.
      #
      # @param value [String, nil] the version string to parse
      # @return [Gem::Version, nil] the parsed version, or nil when the value is blank or unparseable
      def Script.__to_gem_version(value)
        value = value.to_s.strip
        return nil if value.empty?
        Gem::Version.new(value)
      rescue ArgumentError
        nil
      end
      private_class_method :__to_gem_version

      # Tests whether the running Lich satisfies a minimum version.
      #
      # A missing, blank, or unparseable minimum is treated as "no requirement"
      # and passes, so a malformed +required:+ header can never block a script.
      #
      # A prerelease build counts as the release it leads up to (5.23.0-beta.1
      # satisfies 5.23.0), so beta testers can run scripts bumped for that release.
      #
      # @param minimum [String, nil] the minimum version to require; defaults to the calling script's declared +required:+ floor
      # @return [Boolean] true if +LICH_VERSION+ is at least +minimum+, or if no usable minimum is declared/given
      def Script.lich_version_satisfied?(minimum = required_lich_version)
        required = __to_gem_version(minimum)
        return true if required.nil?
        Gem::Version.new(LICH_VERSION).release >= required
      end

      # Enforces a script's minimum Lich version, terminating it if unmet.
      #
      # When the running Lich is too old, emits a frontend-aware notice (via
      # {Lich::Messaging}, which routes correctly for xml/gsl/plain clients) and
      # then stops the calling script. Intended as the one-liner scripts call at
      # startup: +Script.require_lich_version!+.
      #
      # @param minimum [String, nil] the minimum version to require; defaults to the calling script's declared +required:+ floor
      # @return [Boolean] true when the version is satisfied; otherwise false (after the script has been told to exit)
      def Script.require_lich_version!(minimum = required_lich_version)
        return true if lich_version_satisfied?(minimum)
        current = Script.current
        __warn_lich_too_old(current&.name || 'script', minimum)
        current&.exit
        false
      end

      # Emits the standard "your Lich is too old" notice.
      #
      # Output is routed through {Lich::Messaging} so it renders correctly on
      # every frontend (it resolves xml/gsl/plain via Frontend's capability
      # checks rather than poking +$frontend+ directly).
      #
      # @param script_name [String] the script reporting the requirement
      # @param minimum [String] the minimum Lich version the script needs
      # @return [void]
      def Script.__warn_lich_too_old(script_name, minimum)
        Lich::Messaging.msg('bold', '########################################')
        Lich::Messaging.msg('warn', "Script: #{script_name} now requires a newer version of Lich (#{minimum}+) to run.")
        Lich::Messaging.msg('warn', 'Please update to a newer version.')
        Lich::Messaging.msg('warn', "Currently running Lich version: #{LICH_VERSION}")
        Lich::Messaging.msg('warn', 'For help updating visit: https://gswiki.play.net/Lich_(software)/Installation')
        Lich::Messaging.msg('bold', '########################################')
      end
      private_class_method :__warn_lich_too_old

      def Script.__execute(script, on_error:, propagate_jump: false)
        yield
        script.__send__(:__record_successful_exit)
      rescue SystemExit => error
        if error.success?
          script.__send__(:__record_successful_exit)
        else
          script.__send__(:__record_exit_error, error)
        end
      rescue JumpError => error
        raise if propagate_jump

        script.__send__(:__record_exit_error, error)
        on_error.call(error)
      rescue ScriptError, NoMemoryError, SecurityError, SystemStackError, StandardError => error
        script.__send__(:__record_exit_error, error)
        on_error.call(error)
      end
      private_class_method :__execute

      # Pending-only linger bound: queued UI work that never runs (a dropped
      # dispatch) must not keep a finished script alive indefinitely.
      UI_LINGER_PENDING_LIMIT = 30
      # Seconds a finished body waits for a live worker thread to queue UI.
      UI_LINGER_WORKER_GRACE = 1.0

      # Queue-then-exit: a legacy GTK script that queues its window and ends
      # still shows that window, because GTK runs the queued work after the
      # script is gone. When a script body ends with compatibility UI work not
      # yet started, keep the owner running until that work has run and the
      # windows it shows are closed; ;kill still ends it at once. A body that
      # ends with nothing pending stops as before, so scripts that close
      # their own windows in exit handlers are unaffected.
      # @param script [Script] owner whose body has just finished
      # @return [void]
      def Script.__await_ui_linger(script)
        gtk = Lich::Common::ScriptScope.const_get(:Gtk, false) if Lich::Common::ScriptScope.const_defined?(:Gtk, false)
        return unless %i[pending_ui? busy_ui? visible_windows? ui_admissions].all? { |name| gtk.respond_to?(name) }
        return unless script.running? && !script.stopping?

        # A worker thread started just before the body ended may not have
        # queued its UI yet (Thread.new { Gtk.queue { ... } }; exit). Only
        # scripts that use the GTK compatibility layer and queued no UI of
        # their own before the body ended wait for it. Work admitted after
        # the body ended arms the linger even if it has already run by the
        # time this check looks.
        admitted_at_end = gtk.ui_admissions(script)
        queued_after_end = -> { gtk.ui_admissions(script) > admitted_at_end }
        workers = -> { script.thread_group.list.any? { |thread| !thread.equal?(Thread.current) && thread.alive? } }
        if admitted_at_end.zero? && workers.call && Script.__send__(:__legacy_gtk_script?, script)
          grace = Process.clock_gettime(Process::CLOCK_MONOTONIC) + UI_LINGER_WORKER_GRACE
          until gtk.pending_ui?(script) || queued_after_end.call || Process.clock_gettime(Process::CLOCK_MONOTONIC) > grace
            break unless workers.call

            sleep 0.05
          end
        end
        return unless gtk.pending_ui?(script) || queued_after_end.call

        pending_since = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        loop do
          break if !script.running? || script.stopping?

          if gtk.visible_windows?(script)
            pending_since = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          elsif gtk.busy_ui?(script)
            # Pending or still running (a window mid-show is not visible yet).
            break if Process.clock_gettime(Process::CLOCK_MONOTONIC) - pending_since > UI_LINGER_PENDING_LIMIT
          else
            break
          end
          sleep 0.1
        end
      rescue StandardError => error
        Lich.log "UI linger check failed for #{script.name}: #{error.class}"
      end
      private_class_method :__await_ui_linger

      # Whether a script's source names the legacy GTK or GLib API. Read only
      # when its body has ended with live worker threads.
      # @param script [Script]
      # @return [Boolean]
      def Script.__legacy_gtk_script?(script)
        path = script.respond_to?(:file_name) ? script.file_name : nil
        return false unless path && File.file?(path)

        File.read(path, encoding: 'UTF-8', invalid: :replace, undef: :replace).match?(/\b(?:Gtk|GLib)(?:::|\.)/)
      rescue SystemCallError, IOError
        false
      end
      private_class_method :__legacy_gtk_script?

      def Script.__report_script_error(script, error, untrusted:)
        respond "--- Lich: error: #{error}\n\t#{error.backtrace[0..1].join("\n\t")}"
        if untrusted && error.is_a?(SecurityError)
          respond "--- Lich: review this script (#{script.name}) to make sure it isn't malicious, and type #{$clean_lich_char}trust #{script.name}"
        end
        Lich.log "error: #{error}\n\t#{error.backtrace.join("\n\t")}"
      end
      private_class_method :__report_script_error

      def Script.__report_subscript_error(error)
        respond "--- Lich error: #{error}"
        respond error.backtrace.first
        Lich.log "Exception: #{error}\n\t#{error.backtrace.join("\n\t")}"
      end
      private_class_method :__report_subscript_error

      def Script.__report_exec_error(error)
        label =
          case error
          when SyntaxError then 'SyntaxError'
          when LoadError then 'LoadError'
          when ScriptError then 'ScriptError'
          when NoMemoryError then 'NoMemoryError'
          when SecurityError then 'SecurityError'
          when ThreadError then 'ThreadError'
          when SystemStackError then 'SystemStackError'
          else 'Lich error'
          end
        log_label = label == 'Lich error' ? 'Exception' : label
        respond "--- #{label}: #{error}"
        respond(error.is_a?(SecurityError) ? error.backtrace[0..1] : error.backtrace.first)
        Lich.log "#{log_label}: #{error}\n\t#{error.backtrace.join("\n\t")}"
      end
      private_class_method :__report_exec_error

      def Script.__registry_synchronize(&block)
        @@registry_mutex.synchronize(&block)
      end
      private_class_method :__registry_synchronize

      def Script.__running_snapshot
        __registry_synchronize { @@running.dup }
      end
      private_class_method :__running_snapshot

      def Script.__script_owning_thread_group(group)
        __registry_synchronize do
          __prune_completed_stops_locked
          (@@running + @@stopping).uniq.find do |script|
            script.__send__(:__owns_public_thread_group?, group)
          end
        end
      end
      private_class_method :__script_owning_thread_group

      def Script.__shutdown_snapshot
        __registry_synchronize do
          __prune_completed_stops_locked
          (@@running + @@stopping).uniq
        end
      end
      private_class_method :__shutdown_snapshot

      def Script.__prune_completed_stops_locked
        @@stopping.reject! { |script| script.__send__(:__cleanup_complete?) }
      end
      private_class_method :__prune_completed_stops_locked

      def Script.__discard_completed_stop(script)
        __registry_synchronize do
          @@stopping.delete(script) if script.__send__(:__cleanup_complete?)
        end
      end
      private_class_method :__discard_completed_stop

      def Script.list
        __running_snapshot
      end

      def Script.shutdown_scripts
        __shutdown_snapshot
      end

      # Advances teardown that lost its cleanup executor, then returns the
      # scripts still participating in shutdown.
      def Script.progress_shutdown
        scripts = __shutdown_snapshot
        scripts.each { |script| script.__send__(:__refresh_deferred_stop) }
        __shutdown_snapshot
      end

      def Script.begin_shutdown
        @@startup_mutex.synchronize do
          @@shutdown_started = true
          until @@startup_reservations.empty?
            __reap_abandoned_startups_locked
            break if @@startup_reservations.empty?

            @@startup_condition.wait(@@startup_mutex, JOIN_WAIT_INTERVAL)
          end
        end
        shutdown_scripts
      end

      def Script.__begin_start(reservation, name = nil, force: true)
        __resolve_current&.__send__(:__check_script_start_allowed!)
        normalized_name = name&.downcase
        @@startup_mutex.synchronize do
          __reap_abandoned_startups_locked
          return :shutdown if @@shutdown_started
          if normalized_name && !force
            active = __active_named_script(normalized_name)
            starting = __startup_in_progress_locked?(normalized_name)
            return :duplicate if active || starting
          end

          @@startup_generation += 1
          @@startup_reservations[reservation] = [
            normalized_name,
            Thread.current,
            @@startup_generation,
            nil
          ]
          :admitted
        end
      end
      private_class_method :__begin_start

      def Script.__begin_library_start(reservation, name, deadline: nil)
        __resolve_current&.__send__(:__check_script_start_allowed!)
        normalized_name = name.downcase
        @@startup_mutex.synchronize do
          __reap_abandoned_startups_locked
          __completed_start_waiter_expected_locked?(normalized_name)
          return [:shutdown, nil] if @@shutdown_started

          unless __startup_in_progress_locked?(normalized_name)
            completed = __completed_start_value(@@completed_named_starts[normalized_name])
            active = __active_named_script(normalized_name)
            candidate = completed || active
            @@startup_reservations[reservation] = [normalized_name, Thread.current, nil, candidate]
            return [candidate ? :duplicate : :admitted, candidate]
          end

          waiter_token = [Object.new, Thread.current]
          # Holds off Thread#raise, not Thread#kill. A waiter token left behind
          # by a kill names a dead thread, and
          # __completed_start_waiter_expected_locked? drops it on the next
          # lookup. The reservation is reaped once its owner is dead. Exception,
          # not Object: the condition wait below must stay killable, and an
          # Object mask here would hold Thread#kill off through it unless that
          # :immediate block changed with it.
          Thread.handle_interrupt(Exception => :never) do
            begin
              waiters = @@completed_start_waiters[normalized_name]
              unless waiters.is_a?(Set)
                waiters = Set.new
                @@completed_start_waiters[normalized_name] = waiters
              end
              waiters.add(waiter_token)
              Thread.handle_interrupt(Exception => :immediate) do
                while __startup_in_progress_locked?(normalized_name)
                  __reap_abandoned_startups_locked
                  break unless __startup_in_progress_locked?(normalized_name)

                  remaining = __remaining_library_timeout(deadline)
                  if remaining && remaining <= 0
                    raise LibraryJoinTimeout, "script library wait timed out: #{normalized_name}"
                  end
                  wait_for = remaining ? [JOIN_WAIT_INTERVAL, remaining].min : JOIN_WAIT_INTERVAL
                  @@startup_condition.wait(@@startup_mutex, wait_for)
                end
              end
              completed = __completed_start_value(@@completed_named_starts[normalized_name])
              active = __active_named_script(normalized_name)
              candidate = completed || active
              @@startup_reservations[reservation] = [normalized_name, Thread.current, nil, candidate]
              [candidate ? :duplicate : :admitted, candidate]
            ensure
              waiters = @@completed_start_waiters[normalized_name]
              if waiters.is_a?(Set)
                waiters.delete(waiter_token)
                if waiters.empty?
                  @@completed_start_waiters.delete(normalized_name)
                  @@completed_named_starts.delete(normalized_name)
                end
              end
            end
          end
        end
      end
      private_class_method :__begin_library_start

      def Script.__active_named_script(name)
        __registry_synchronize do
          running = @@running.find { |script| script.name.casecmp?(name) }
          running || @@stopping.find do |script|
            script.name.casecmp?(name) && !script.__send__(:__cleanup_complete?)
          end
        end
      end
      private_class_method :__active_named_script

      def Script.__finish_start(reservation, script = nil, preserve_completed: false)
        @@startup_mutex.synchronize do
          entry = @@startup_reservations.delete(reservation)
          name = entry&.first
          generation = entry&.[](2)
          if name&.start_with?('lib')
            current_generation = __completed_start_generation(@@completed_named_starts[name])
            if !preserve_completed && generation && generation >= current_generation
              @@completed_named_starts.delete(name)
              handoff_expected = __completed_start_waiter_expected_locked?(name) ||
                                 __library_handoff_reserved_locked?(name)
              if script && handoff_expected
                @@completed_named_starts[name] = [generation, script]
              end
            end
          end
          @@startup_condition.broadcast
        end
      end
      private_class_method :__finish_start

      def Script.__reserved_start_candidate(reservation)
        @@startup_mutex.synchronize do
          entry = @@startup_reservations[reservation]
          entry&.[](3)
        end
      end
      private_class_method :__reserved_start_candidate

      def Script.__publish_to_registry(admitted:)
        @@startup_mutex.synchronize do
          raise ThreadError, 'cannot publish a script while shutting down' if @@shutdown_started && !admitted

          yield
        end
      end
      private_class_method :__publish_to_registry

      def Script.__discard_completed_start(name, script)
        normalized_name = name.downcase
        @@startup_mutex.synchronize do
          completed = __completed_start_value(@@completed_named_starts[normalized_name])
          @@completed_named_starts.delete(normalized_name) if completed.equal?(script)
        end
      end
      private_class_method :__discard_completed_start

      def Script.__completed_start_value(entry)
        entry = entry[1] if entry.is_a?(Array) && entry.first.is_a?(Integer)
        entry.is_a?(WeakRef) ? entry.__getobj__ : entry
      rescue WeakRef::RefError
        nil
      end
      private_class_method :__completed_start_value

      def Script.__completed_start_generation(entry)
        return entry.first if entry.is_a?(Array) && entry.first.is_a?(Integer)

        0
      end
      private_class_method :__completed_start_generation

      def Script.__completed_start_waiter_expected_locked?(name)
        waiters = @@completed_start_waiters[name]
        return (waiters || 0).to_i.positive? unless waiters.is_a?(Set)

        waiters.delete_if do |token|
          token.is_a?(Array) && token.last.is_a?(Thread) && !token.last.alive?
        end
        if waiters.empty?
          @@completed_start_waiters.delete(name)
          @@completed_named_starts.delete(name)
          false
        else
          true
        end
      end
      private_class_method :__completed_start_waiter_expected_locked?

      def Script.__peek_completed_start(name)
        @@startup_mutex.synchronize do
          __completed_start_value(@@completed_named_starts[name.downcase])
        end
      end
      private_class_method :__peek_completed_start

      def Script.__reap_abandoned_startups_locked
        previous_size = @@startup_reservations.size
        @@startup_reservations.delete_if { |_reservation, (_name, owner)| !owner.alive? }
        @@startup_condition.broadcast if @@startup_reservations.size < previous_size
      end
      private_class_method :__reap_abandoned_startups_locked

      def Script.__startup_in_progress_locked?(name)
        @@startup_reservations.any? { |_reservation, (reserved_name, _owner)| reserved_name == name }
      end
      private_class_method :__startup_in_progress_locked?

      def Script.__library_handoff_reserved_locked?(name)
        @@startup_reservations.any? do |_reservation, (reserved_name, owner, generation)|
          reserved_name == name && owner == Thread.current && generation.nil?
        end
      end
      private_class_method :__library_handoff_reserved_locked?

      def Script.__remaining_library_timeout(deadline)
        return nil unless deadline

        [deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC), 0].max
      end
      private_class_method :__remaining_library_timeout

      def Script.__await_thread_gate(gate, owner, abandoned_value)
        loop do
          return gate.pop(true)
        rescue ThreadError
          unless owner.alive?
            begin
              return gate.pop(true)
            rescue ThreadError
              return abandoned_value
            end
          end

          sleep JOIN_WAIT_INTERVAL
        end
      end
      private_class_method :__await_thread_gate

      # Starts an anonymous child script owned by the current script.
      #
      # @yield required block executed by the new script
      # @return [SubScript] the started anonymous script
      # @raise [ArgumentError] when no block is given
      # @raise [ThreadError] when shutdown or parent teardown rejects startup
      def Script.subscript(&block)
        subscript = SubScript.start(:parent => Script.current, :quiet => true, &block)
        return subscript if subscript

        raise ThreadError, 'subscript startup rejected during shutdown or parent teardown'
      end

      # Starts a named script and registers it as a child of the current script.
      # Outside a script worker, this behaves like {Script.start}.
      #
      # @param args [Array] {.start} arguments, including optional
      #   +execution_guard: Proc+ in the existing options hash
      # @return [Script, nil] the started script, or nil when startup fails
      def Script.start_child(*args)
        parent = Script.current
        return Script.start(*args) unless parent

        parent.__send__(:__launch_child) { @@elevated_script_start.call(args, parent) }
      end

      # Starts a child script and waits for it to finish.
      #
      # The returned script has always terminated: inspect
      # {#completed_successfully?} / {#exit_error} to distinguish success from
      # a crash. Startup refusal and timeout raise instead of overloading the
      # return value, and a timed-out child is torn down before the raise, so
      # no unsupervised child ever survives this call.
      #
      # @param args [Array] arguments forwarded to {.start_child}
      # @param timeout [Numeric, nil] maximum seconds to wait, or nil to wait indefinitely
      # @param execution_guard [Proc, nil] optional lifetime policy, as in {.start}
      # @param allow_script_starts [Boolean, nil] override the policy's script-start
      #   permission; nil retains the options hash value (default true)
      # @return [Script] the terminated child
      # @raise [ArgumentError] when the timeout is negative, before the child starts
      # @raise [StartError] when the child cannot be started
      # @raise [TimeoutError] when the child outlives the timeout, after its teardown
      def Script.run_child(*args, timeout: nil, execution_guard: nil, allow_script_starts: nil)
        raise ArgumentError, 'timeout must be non-negative' if timeout && timeout.negative?

        overrides = {}
        overrides[:execution_guard] = execution_guard unless execution_guard.nil?
        overrides[:allow_script_starts] = allow_script_starts unless allow_script_starts.nil?
        unless overrides.empty?
          args = args.dup
          if args.last.is_a?(Hash)
            args[-1] = args.last.merge(overrides)
          else
            args << overrides
          end
        end
        child = Script.start_child(*args)
        unless child
          name = args.first.is_a?(Hash) ? args.first[:name] : args.first
          raise StartError, "script failed to start: #{name}"
        end
        return child if child.join(timeout)

        child.kill_sync
        raise TimeoutError.new(child)
      end

      # Marks the current script as hidden and protected from kill-all and
      # pause-all commands.
      #
      # @return [Script, false] the current script, or false outside a script
      def Script.daemon_me
        return false unless (script = Script.current)

        script.hidden = true
        script.no_kill_all = true
        script.no_pause_all = true
        script
      end

      # Resolves the script bound to the current thread, without waiting out
      # any pause. Used by Script.current and by other checkpoints that need
      # to know "who's calling" before gating on that caller's pause state.
      #
      # @return [Script, nil] the script bound to Thread.current, or nil
      # @api private
      def Script.__resolve_current
        script = Thread.current.thread_variable_get(CLEANUP_SCRIPT_THREAD_KEY)
        script ||= __running_snapshot.find { |candidate| candidate.has_thread?(Thread.current) }
        script
      end
      private_class_method :__resolve_current

      # Resolves the calling script for core seams that must not add a pause
      # checkpoint, including raw writes made while holding a caller's lock.
      #
      # @return [Script, nil] the script bound to Thread.current, or nil
      # @api private
      def Script.current_without_pause
        __resolve_current
      end

      # Returns the script bound to the calling thread.
      #
      # Blocks the calling thread while that script is paused (unless it has
      # opted out via +ignore_pause+) before returning, so callers cannot
      # observe or act past a pause. This includes indirect callers such as
      # {.running?}, {.start}, and {.run} that use it (or the equivalent
      # {#wait_while_paused!} checkpoint) internally.
      #
      # @return [Script, nil] the calling script, or nil when called with no
      #   script bound to the current thread (e.g. from the core/CLI)
      def Script.current
        script = __resolve_current
        script&.wait_while_paused!
        script
      end

      # Native helpers use this sleep checkpoint so opted-in scripts can unwind
      # a long roundtime/retry wait. Ordinary scripts keep the original sleep
      # behavior; resolving the caller here does not add a pause checkpoint.
      #
      # @param seconds [Numeric] requested duration
      # @return [Numeric] sleep result
      # @raise [ArgumentError] if the duration is invalid for the active sleep mode
      # @raise [ScriptExecutionGuard::Interrupted] if the caller's policy cancels
      def Script.execution_sleep(seconds)
        script = __resolve_current
        script ? script.execution_sleep(seconds) : Kernel.sleep(seconds)
      end

      # Starts a script, blocking first if the calling script is paused.
      #
      # @param args [Array] arguments forwarded to the underlying script
      #   start machinery (script name, params, flags -- see callers for the
      #   accepted shapes)
      # @option args [Proc, nil] :execution_guard optional observation-only
      #   policy installed before execution, retained through teardown callbacks,
      #   and removed after all owned workers stop. No child inheritance.
      # @option args [Boolean] :allow_script_starts (true) false forbids new
      #   native script launches from this guarded script, including during cleanup
      # @return [Script, nil] the started script, or nil on failure
      # @note Blocks the calling thread while it is itself paused (unless
      #   exempt via +ignore_pause+) before starting anything; a no-op wait
      #   when called with no script bound to the current thread.
      def Script.start(*args)
        __resolve_current&.wait_while_paused!
        @@elevated_script_start.call(args, nil)
      end

      # Starts a script and blocks the calling thread until it finishes.
      #
      # @param args [Array] arguments forwarded to {.start}
      # @return [Script, nil] the started script's own return value from
      #   {Script#join}, or nil if it failed to start
      # @note Blocks the calling thread while it is itself paused (unless
      #   exempt via +ignore_pause+) before starting anything, the same as
      #   {.start}.
      def Script.run(*args)
        __resolve_current&.wait_while_paused!
        if (s = @@elevated_script_start.call(args, nil))
          s.join
        end
      end

      # Loads a script library once and waits for its execution to finish.
      #
      # @param library [String, Symbol] library name, with or without the lib prefix
      # @param timeout [Numeric, nil] maximum time spent waiting on startup
      #   coordination and script completion, or nil to wait indefinitely;
      #   synchronous script construction is not preempted
      # @return [true]
      # @raise [ArgumentError] when the library name is empty
      # @raise [LoadError] when the library cannot be found or started
      def Script.loadlib(library, timeout: nil)
        raise ArgumentError, 'timeout must be non-negative' if timeout && timeout.negative?

        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout if timeout
        library_name = library.to_s.downcase
        library_name = "lib#{library_name}" unless library_name.start_with?('lib')
        raise ArgumentError, 'library name cannot be empty' if library_name == 'lib'
        resolved_file = __find_script_file(library_name)
        raise LoadError, "script library not found: #{library_name}" unless resolved_file

        library_name = __script_registry_name(resolved_file).downcase

        loading = @@library_mutex.synchronize { @@loading_libraries[library_name] }
        if loading
          begin
            __join_library(library_name, loading, __remaining_library_timeout(deadline))
            return __commit_library_completion(library_name, loading)
          rescue LibraryJoinTimeout
            raise
          rescue LoadError => e
            raise if e.message.start_with?('cyclic script library dependency:')

            @@library_mutex.synchronize do
              if @@loading_libraries[library_name].equal?(loading)
                @@loading_libraries.delete(library_name)
                @@loaded_libraries.delete(library_name)
                @@loaded_library_owners.delete(library_name)
              end
            end
          end
        end

        startup_reservation = Object.new
        prepared = begin
          startup_status, completed_start = __begin_library_start(
            startup_reservation,
            library_name,
            :deadline => deadline
          )
          raise LoadError, "cannot load script library during shutdown: #{library_name}" if startup_status == :shutdown

          running = __running_snapshot.find { |candidate| candidate.name.casecmp?(library_name) }
          script, already_loaded, owns_loading, start_required = @@library_mutex.synchronize do
            if (loading = @@loading_libraries[library_name])
              [loading, false, false, false]
            elsif (candidate = completed_start || running)
              @@loading_libraries[library_name] = candidate
              [candidate, false, true, false]
            elsif @@loaded_libraries.include?(library_name)
              [nil, true, false, false]
            else
              [nil, false, true, true]
            end
          end

          if start_required
            remaining = __remaining_library_timeout(deadline)
            if remaining && remaining <= 0
              raise LibraryJoinTimeout, "script library wait timed out: #{library_name}"
            end
            script = Script.start(library_name, { :force => true })
            raise LoadError, "failed to start script library: #{library_name}" unless script

            @@library_mutex.synchronize { @@loading_libraries[library_name] = script }
          end
          __discard_completed_start(library_name, script) if script

          [script, already_loaded, owns_loading]
        ensure
          begin
            reserved_candidate = __reserved_start_candidate(startup_reservation)
            if reserved_candidate
              script ||= reserved_candidate
              @@library_mutex.synchronize do
                @@loading_libraries[library_name] ||= reserved_candidate
              end
            end
            __finish_start(startup_reservation, nil, :preserve_completed => start_required == true)
          ensure
            if start_required
              script ||= __peek_completed_start(library_name)
              if script
                @@library_mutex.synchronize { @@loading_libraries[library_name] ||= script }
              end
            end
            published_script = script || @@library_mutex.synchronize { @@loading_libraries[library_name] }
            __discard_completed_start(library_name, published_script) if published_script
          end
        end
        script, already_loaded, owns_loading = prepared
        return true if already_loaded

        begin
          __join_library(library_name, script, __remaining_library_timeout(deadline))
        rescue LibraryJoinTimeout
          raise
        rescue ScriptError, StandardError
          if owns_loading
            @@library_mutex.synchronize do
              @@loading_libraries.delete(library_name) if @@loading_libraries[library_name].equal?(script)
            end
          end
          raise
        end

        __commit_library_completion(library_name, script)
      end

      # Runs each loaded script library again using a stable registry snapshot.
      #
      # @param timeout [Numeric, nil] maximum seconds to wait for each library
      # @return [Boolean] whether every library completed successfully
      def Script.reloadlibs(timeout: LIBRARY_RELOAD_TIMEOUT)
        current_library = Script.current&.name&.downcase
        successful = true
        libraries = @@library_mutex.synchronize do
          @@loaded_libraries | Set.new(@@reloading_libraries.keys)
        end
        libraries.each do |library|
          next if library == current_library

          reload_token = Object.new
          @@library_mutex.synchronize do
            @@reloading_libraries[library] ||= Set.new
            @@reloading_libraries[library].add(reload_token)
            if @@loaded_libraries.delete?(library)
              loaded_owner = @@loaded_library_owners[library]
              loading_script = @@loading_libraries[library]
              if loaded_owner && loading_script&.object_id == loaded_owner
                @@loading_libraries.delete(library)
              end
              @@loaded_library_owners.delete(library)
            end
          end
          Script.loadlib(library, :timeout => timeout)
          @@library_mutex.synchronize do
            if @@loaded_libraries.include?(library)
              @@reloading_libraries.delete(library)
            else
              reloaders = @@reloading_libraries[library]
              reloaders&.delete(reload_token)
              @@reloading_libraries.delete(library) if reloaders && reloaders.empty?
            end
          end
        rescue LoadError => e
          successful = false
          @@library_mutex.synchronize do
            reloaders = @@reloading_libraries[library]
            reloaders&.delete(reload_token)
            @@reloading_libraries.delete(library) if reloaders && reloaders.empty?
          end
          Lich.log("error: failed to reload script library #{library}: #{e.message}")
        end
        successful
      end

      # Returns a snapshot of loaded script library names.
      #
      # @return [Set<String>]
      def Script.libs
        @@library_mutex.synchronize { @@loaded_libraries.dup }
      end

      def Script.__join_library(library_name, script, timeout = nil)
        caller_script = Script.current
        dependency_token = [Object.new, Thread.current]
        # Holds off Thread#raise, not Thread#kill. A dependency token left
        # behind by a kill names a dead thread, and __prune_library_waits_locked
        # drops it before the next cycle check reads the graph. Exception, not
        # Object: the join below must stay killable, and an Object mask here
        # would hold Thread#kill off through it unless that :immediate block
        # changed with it.
        Thread.handle_interrupt(Exception => :never) do
          begin
            @@library_mutex.synchronize do
              if caller_script
                if __library_dependency_reaches?(script, caller_script)
                  raise LoadError, "cyclic script library dependency: #{library_name}"
                end
                dependencies = @@library_waits[caller_script]
                dependencies = {} unless dependencies.is_a?(Hash)
                @@library_waits[caller_script] = dependencies
                if dependencies.key?(script)
                  dependencies[script].add(dependency_token)
                else
                  dependencies[script] = Set[dependency_token]
                end
              end
            end

            joined = Thread.handle_interrupt(Exception => :immediate) do
              script.join(timeout)
            end
            raise LibraryJoinTimeout, "script library wait timed out: #{library_name}" unless joined
          ensure
            if caller_script
              @@library_mutex.synchronize do
                dependencies = @@library_waits[caller_script]
                if dependencies.is_a?(Hash)
                  tokens = dependencies[script]
                  tokens&.delete(dependency_token)
                  dependencies.delete(script) if tokens && tokens.empty?
                  @@library_waits.delete(caller_script) if dependencies.empty?
                elsif dependencies.equal?(script)
                  @@library_waits.delete(caller_script)
                end
              end
            end
          end
        end
      end
      private_class_method :__join_library

      def Script.__commit_library_completion(library_name, script)
        error = script.exit_error
        completed = script.completed_successfully?
        @@library_mutex.synchronize do
          if @@loading_libraries[library_name].equal?(script)
            if error || !completed
              @@loaded_libraries.delete(library_name)
              @@loaded_library_owners.delete(library_name)
            else
              @@loaded_library_owners[library_name] = script.object_id
              @@loaded_libraries.add(library_name)
            end
            @@loading_libraries.delete(library_name)
          end
        end
        __validate_library_completion(library_name, script)
        true
      end
      private_class_method :__commit_library_completion

      def Script.__validate_library_completion(library_name, script)
        error = script.exit_error
        raise LoadError, "script library failed: #{library_name}: #{error.message}" if error
        raise LoadError, "script library did not complete: #{library_name}" unless script.completed_successfully?
      end
      private_class_method :__validate_library_completion

      def Script.__library_dependency_reaches?(start, target, visited = Set.new)
        __prune_library_waits_locked(target) if visited.empty?
        return true if start.equal?(target)
        return false unless start
        return false if visited.include?(start)

        visited.add(start)
        dependencies = @@library_waits[start]
        dependencies = dependencies.is_a?(Hash) ? dependencies.keys : Array(dependencies)
        dependencies.any? { |dependency| __library_dependency_reaches?(dependency, target, visited) }
      end
      private_class_method :__library_dependency_reaches?

      def Script.__prune_library_waits_locked(preserve = nil)
        @@library_waits.delete_if do |caller, dependencies|
          next false unless dependencies.is_a?(Hash)

          dependencies.delete_if do |_target, tokens|
            tokens.delete_if do |token|
              token.is_a?(Array) && token.last.is_a?(Thread) && !token.last.alive?
            end
            tokens.empty?
          end
          dependencies.empty? && !caller.equal?(preserve)
        end
      end
      private_class_method :__prune_library_waits_locked

      # Checks whether a script by that name is currently running.
      #
      # @param name [String] script name (case-insensitive)
      # @return [Boolean] true if a running script matches
      # @note Blocks the calling thread while it is itself paused (unless
      #   exempt via +ignore_pause+) before checking; a no-op wait when
      #   called with no script bound to the current thread. A paused caller
      #   can therefore block here indefinitely -- this is not a plain,
      #   always-immediate predicate.
      def Script.running?(name)
        __resolve_current&.wait_while_paused!
        __running_snapshot.any? { |i| (i.name =~ /^#{name}$/i) }
      end

      def Script.pause(name = nil)
        if name.nil?
          Script.current.pause
          Script.current
        else
          running = __running_snapshot
          if (s = (running.find { |i| (i.name == name) and not i.paused? }) || (running.find { |i| (i.name =~ /^#{name}$/i) and not i.paused? }))
            s.pause
            true
          else
            false
          end
        end
      end

      def Script.unpause(name)
        running = __running_snapshot
        if (s = (running.find { |i| (i.name == name) and i.paused? }) || (running.find { |i| (i.name =~ /^#{name}$/i) and i.paused? }))
          s.unpause
          true
        else
          false
        end
      end

      # Stops a running script by name.
      #
      # Used for ordinary runtime stops and, with +context: :shutdown+, by
      # shutdown teardown and +die_with+ propagation. The context is forwarded to
      # {Script#kill} so shutdown kills stay inline (avoiding a cleanup thread per
      # script) rather than reintroducing the thread burst inline teardown removes.
      #
      # @param name [String] script name (exact match, then case-insensitive)
      # @param context [Symbol] kill context forwarded to {Script#kill}
      #   (:runtime or :shutdown)
      # @return [Boolean] true when a matching running script was found and stopped
      # @note Blocks the calling thread while it is itself paused (unless
      #   exempt via +ignore_pause+) before taking effect on the named
      #   script; a no-op wait when called with no script bound to the
      #   current thread (e.g. from the core/CLI).
      def Script.kill(name, context: :runtime)
        unless VALID_KILL_CONTEXTS.include?(context)
          raise ArgumentError, "invalid script kill context: #{context.inspect}"
        end

        __resolve_current&.wait_while_paused!

        running = __running_snapshot
        if (s = (running.find { |i| i.name == name }) || (running.find { |i| i.name =~ /^#{name}$/i }))
          s.killed_externally = true
          s.kill_source = caller[0..2]
          s.kill(context: context)
          true
        else
          false
        end
      end

      # Requests teardown for scripts eligible for kill-all.
      #
      # @param force [Boolean] include hidden and kill-all-protected scripts
      # @param context [Symbol] lifecycle context forwarded to {Script#kill}
      # @return [Integer] number of scripts selected
      # @note Blocks the calling thread while it is itself paused (unless
      #   exempt via +ignore_pause+) before selecting scripts to kill; a
      #   no-op wait when called with no script bound to the current thread.
      def Script.kill_all(force: false, context: :runtime)
        unless VALID_KILL_CONTEXTS.include?(context)
          raise ArgumentError, "invalid script kill context: #{context.inspect}"
        end

        __resolve_current&.wait_while_paused!

        scripts = force ? Script.list : Script.running.reject(&:no_kill_all)
        scripts.each { |script| script.kill(context: context) }
        scripts.length
      end

      def Script.paused?(name)
        running = __running_snapshot
        if (s = (running.find { |i| i.name == name }) || (running.find { |i| i.name =~ /^#{name}$/i }))
          s.paused?
        else
          nil
        end
      end

      def Script.exists?(script_name)
        @@elevated_exists.call(script_name)
      end

      # Whether {Script.start} would launch a script registered under this
      # exact name. This is the launcher's own resolution, not
      # {Script.exists?}: it accepts only lic/rb/cmd/wiz, so a .lich-only
      # script is visible but not launchable, and it requires the resolved
      # file to register under +script_name+, so a prefix match such as
      # +moonwatch2.lic+ is not launchable as +moonwatch+. Matching follows the
      # launcher, which is case-insensitive.
      #
      # @param script_name [String, nil] bare script name
      # @return [Boolean] whether Script.start has a file to launch
      def Script.startable_as?(script_name)
        return false unless script_name.is_a?(String) && !script_name.empty?

        file_name = __find_script_file(script_name)
        return false if file_name.nil?

        __script_registry_name(file_name).casecmp?(script_name) ? true : false
      end

      def Script.new_downstream_xml(line)
        for script in __running_snapshot
          script.downstream_buffer.push(line.chomp) if script.want_downstream_xml
        end
      end

      def Script.new_upstream(line)
        for script in __running_snapshot
          script.upstream_buffer.push(line.chomp) if script.want_upstream
        end
      end

      def Script.new_downstream(line)
        __running_snapshot.each { |script|
          script.downstream_buffer.push(line.chomp) if script.want_downstream
          unless script.watchfor.empty?
            script.watchfor.each_pair { |trigger, action|
              if line =~ trigger
                start_gate = Queue.new
                worker_registered = false
                gate_release_failed = false
                launcher_thread = Thread.current
                begin
                  new_thread = Thread.new {
                    next unless Script.__send__(:__await_thread_gate, start_gate, launcher_thread, false)

                    sleep 0.011 until Script.current
                    begin
                      action.call
                    rescue
                      echo "watchfor error: #{$!}"
                    end
                  }
                  worker_registered = script.__send__(:__register_worker, new_thread)
                ensure
                  # Holds off Thread#raise, not Thread#kill. If a kill of this
                  # thread stops the block early, the action thread finds its
                  # launcher dead at the gate and exits without running, and a
                  # dead thread drops out of the script's worker group. Exception,
                  # not Object: nothing here needs protecting from a kill.
                  Thread.handle_interrupt(Exception => :never) do
                    begin
                      start_gate << worker_registered
                    rescue Exception # rubocop:disable Lint/RescueException
                      gate_release_failed = true
                      raise
                    ensure
                      unless worker_registered && !gate_release_failed
                        new_thread&.kill
                        new_thread&.join
                      end
                    end
                  end
                end
              end
            }
          end
        }
      end

      def Script.new_script_output(line)
        for script in __running_snapshot
          script.downstream_buffer.push(line.chomp) if script.want_script_output
        end
      end

      def Script.log(data)
        @@elevated_log.call(data)
      end

      # Opens the calling script's own SQLite file, DATA_DIR/<script name>.db3.
      #
      # Each call opens a new connection; the script closes it. The connection
      # comes from Lich.open_sqlite_db, so it may be used from more than one
      # thread of the script (its main thread and a hook, say): its calls into
      # SQLite run one at a time, and a kill or Timeout that arrives during one
      # is held until SQLite returns. A bare SQLite3::Database has neither
      # protection, and on Windows a second thread or an interrupt arriving
      # while it waits for a lock can freeze the whole process (#2254).
      #
      # A statement that finds the file locked, by another character's Lich for
      # example, waits up to Lich.sqlite_busy_timeout_ms for the lock and only
      # then raises SQLite3::BusyException. Before this connection had a busy
      # timeout it raised at once; a script that wants that back sets
      # db.busy_timeout = 0 on the connection it is given.
      #
      # @return [SQLite3::Database, nil] nil, after a message, when the caller
      #   is an exec script, a script named lich, or not a script
      #
      # @example Keep a table in the script's own file
      #   db = Script.db
      #   db.execute('CREATE TABLE IF NOT EXISTS seen (name TEXT PRIMARY KEY)')
      #   db.execute('INSERT OR IGNORE INTO seen (name) VALUES (?)', [name])
      #   before_dying { db.close }
      #
      # @note A script that opens any other database file from more than one
      #   thread should open it with Lich.open_sqlite_db(path), or
      #   Lich.open_sequel_sqlite(path) for Sequel, for the same reason.
      # @see Lich.open_sqlite_db
      def Script.db
        @@elevated_db.call
      end

      # Opens DATA_DIR/<script name>.<ext> for the calling script.
      #
      # @param ext [String] file extension. 'db3' (any case) returns the same
      #   kind of SQLite connection as {Script.db}, and mode is ignored
      # @param mode [String] File.open mode for any other extension
      # @return [File, SQLite3::Database, nil] nil, after a message, when the
      #   caller is an exec script, a script named lich or entry, or not a script
      #
      # @example The alias script's database
      #   db = Script.open_file('db3')
      #
      # @see Script.db
      def Script.open_file(ext, mode = 'r', &block)
        @@elevated_open_file.call(ext, mode, block)
      end

      def Script.at_exit(&block)
        if (script = Script.current)
          script.at_exit(&block)
        else
          respond "--- Lich: error: Script.at_exit: can't identify calling script"
          return false
        end
      end

      def Script.clear_exit_procs
        if (script = Script.current)
          script.clear_exit_procs
        else
          respond "--- Lich: error: Script.clear_exit_procs: can't identify calling script"
          return false
        end
      end

      def Script.exit!
        if (script = Script.current)
          script.exit!
        else
          respond "--- Lich: error: Script.exit!: can't identify calling script"
          return false
        end
      end

      # moved from lich.rbw 2024
      def Script.self
        Script.current
      end

      def Script.running
        list = Array.new
        for script in __running_snapshot
          list.push(script) unless script.hidden
        end
        return list
      end

      def Script.index
        Script.running
      end

      def Script.hidden
        list = Array.new
        for script in __running_snapshot
          list.push(script) if script.hidden
        end
        return list
      end

      def Script.namescript_incoming(line)
        Script.new_downstream(line)
      end

      if (RUBY_VERSION =~ /^2\.[012]\./)
        def Script.trust(script_name)
          # fixme: case sensitive blah blah
          if not caller.any? { |c| c =~ /eval|run/ }
            begin
              Lich.db.execute('INSERT OR REPLACE INTO trusted_scripts(name) values(?);', [script_name.encode('UTF-8')])
            rescue SQLite3::BusyException
              sleep 0.1
              retry
            end
            true
          else
            respond '--- error: scripts may not trust scripts'
            false
          end
        end

        def Script.distrust(script_name)
          begin
            there = Lich.db.get_first_value('SELECT name FROM trusted_scripts WHERE name=?;', [script_name.encode('UTF-8')])
          rescue SQLite3::BusyException
            sleep 0.1
            retry
          end
          if there
            begin
              Lich.db.execute('DELETE FROM trusted_scripts WHERE name=?;', [script_name.encode('UTF-8')])
            rescue SQLite3::BusyException
              sleep 0.1
              retry
            end
            true
          else
            false
          end
        end

        def Script.list_trusted
          list = Array.new
          begin
            Lich.db.execute('SELECT name FROM trusted_scripts;').each { |name| list.push(name[0]) }
          rescue SQLite3::BusyException
            sleep 0.1
            retry
          end
          list
        end
      else
        def Script.trust(_script_name)
          true
        end

        def Script.distrust(_script_name)
          false
        end

        def Script.list_trusted
          []
        end
      end

      class << self
        private

        # Returns whether script-kill aggregate metrics should be collected.
        #
        # The feature flag defaults off. Keeping the check behind this helper
        # gives later runtime-facade work one narrow place to replace the flag
        # lookup with a cached runtime mode or diagnostics service.
        #
        # @return [Boolean]
        def __script_kill_metrics_enabled?
          return false unless defined?(Lich::Common::FeatureFlags)

          Lich::Common::FeatureFlags.enabled?(KILL_METRICS_FEATURE_FLAG)
        rescue StandardError => e
          Lich.log("warning: script kill metrics flag check failed: #{e.class}: #{e.message}") if defined?(Lich) && Lich.respond_to?(:log)
          false
        end

        # Records one non-shutdown script kill and logs the completed previous
        # minute when the current event rolls into a new minute bucket.
        #
        # This intentionally stores process-local, aggregate-only telemetry.
        # It does not persist script names, emit per-kill logs, or count process
        # shutdown stops. The goal is low-noise lifecycle diagnostics for
        # release validation, not user-visible runtime reporting.
        #
        # @param duration_ms [Float] elapsed kill processing time in milliseconds
        # @param failed [Boolean] whether the kill cleanup path raised
        # @return [void]
        # @api private
        def __record_kill_metric(duration_ms:, failed:)
          current_minute = Time.now.to_i / 60
          summary = nil

          @@kill_metrics_mutex.synchronize {
            if @@kill_metrics[:minute] && @@kill_metrics[:minute] != current_minute
              summary = @@kill_metrics.dup
              __reset_kill_metrics_bucket
            end

            @@kill_metrics[:minute] = current_minute
            @@kill_metrics[:runtime_stops] += 1
            @@kill_metrics[:duration_total_ms] += duration_ms
            @@kill_metrics[:duration_max_ms] = [@@kill_metrics[:duration_max_ms], duration_ms].max
            @@kill_metrics[:failures] += 1 if failed
          }

          __log_kill_metric_summary(summary) if summary
        end

        # Clears the current script-kill metric bucket while preserving the
        # mutex and hash identity used by tests and future runtime adapters.
        #
        # @return [void]
        # @api private
        def __reset_kill_metrics_bucket
          @@kill_metrics[:runtime_stops] = 0
          @@kill_metrics[:duration_total_ms] = 0.0
          @@kill_metrics[:duration_max_ms] = 0.0
          @@kill_metrics[:failures] = 0
        end

        # Emits a compact aggregate summary for a completed minute bucket.
        #
        # Callers only reach this method when the kill metrics feature flag is
        # enabled and a minute rollover has occurred. The message is deliberately
        # aggregate-only to avoid noisy per-script diagnostics in normal play.
        #
        # @param summary [Hash] completed metric bucket
        # @return [void]
        # @api private
        def __log_kill_metric_summary(summary)
          return unless summary[:runtime_stops].positive?

          avg_ms = summary[:duration_total_ms] / summary[:runtime_stops]
          Lich.log(
            "debug: script kill metrics runtime_stops_last_minute=#{summary[:runtime_stops]} " \
            "avg_ms=#{format('%.2f', avg_ms)} max_ms=#{format('%.2f', summary[:duration_max_ms])} " \
            "failures=#{summary[:failures]}"
          )
        end
      end

      # Builds a script body and its lifecycle state. Body-read failures retain
      # their original exception so execution cannot succeed or cache a library;
      # the empty body still follows normal startup and teardown.
      #
      # @param args [Hash] script file, arguments, quiet and publication options
      def initialize(args)
        @file_name = args[:file]
        @name = /.*[\/\\]+([^\.]+)\./.match(@file_name).captures.first
        @custom = (/.*[\/\\]+(custom)[\/\\]+[^\.]+\./.match(@file_name).captures.nil? ? false : true)
        if args[:args].is_a?(String)
          if args[:args].empty?
            @vars = Array.new
          else
            @vars = [args[:args]]
            @vars.concat(args[:args].scan(/[^\s"]*(?<!\\)"(?:\\"|[^"])+(?<!\\)"[^\s]*|(?:\\"|[^"\s])+/).collect { |s| s.gsub(/(?<!\\)"/, '').gsub('\\"', '"') })
          end
        elsif args[:args].is_a?(Array)
          unless (args[:args].nil? || args[:args].empty?)
            @vars = [args[:args].join(" ")]
            @vars.concat args[:args]
          else
            @vars = Array.new
          end
        else
          @vars = Array.new
        end
        @quiet = (args[:quiet] ? true : false)
        @downstream_buffer = LimitedArray.new
        @downstream_buffer.max_size = 400
        @want_downstream = true
        @want_downstream_xml = false
        @want_script_output = false
        @upstream_buffer = LimitedArray.new
        @want_upstream = false
        @unique_buffer = LimitedArray.new
        @watchfor = Hash.new
        @at_exit_procs = Array.new
        @die_with = Array.new
        @paused = false
        @hidden = false
        @no_pause_all = false
        @no_kill_all = false
        @silent = false
        @safe = false
        @no_echo = false
        @match_stack_labels = Array.new
        @match_stack_strings = Array.new
        @label_order = Array.new
        @labels = Hash.new
        @killer_mutex = Mutex.new
        @killed_externally = false
        @kill_source = nil
        @kill_requested = false
        @cleanup_started = false
        @completed_successfully = false
        @ignore_pause = false
        data = []
        reader = @file_name =~ /\.gz$/i ? Zlib::GzipReader : File
        begin
          reader.open(@file_name) { |f| data = f.readlines.collect { |line| line.chomp } }
        rescue StandardError => error
          data = []
          __record_exit_error(error)
          respond "--- Lich: error reading script file (#{@file_name}): #{error}"
        end
        @quiet = true if data[0] =~ /^[\t\s]*#?[\t\s]*(?:quiet|hush)$/i
        @current_label = '~start'
        @labels[@current_label] = String.new
        @label_order.push(@current_label)
        for line in data
          if line =~ /^([\d_\w]+):$/
            @current_label = $1
            @label_order.push(@current_label)
            @labels[@current_label] = String.new
          else
            @labels[@current_label].concat "#{line}\n"
          end
        end
        data = nil
        @current_label = @label_order[0]
        @thread_group = ThreadGroup.new
        __publish if args.fetch(:publish, true)
        # return self
      end

      # Stops this script and runs its before_dying/at_exit handlers.
      #
      # Runtime kills can optionally feed aggregate lifecycle metrics. Shutdown
      # kills still run normal script cleanup, but are ignored by those metrics
      # because process exit can stop many scripts for reasons unrelated to
      # ordinary script churn.
      #
      # Runtime kills run cleanup in a dedicated thread so the caller is not
      # blocked. The process shutdown drain runs cleanup inline: spawning one
      # cleanup thread per script in long sessions can push the process past the
      # OS thread ceiling ("can't alloc thread"). Shutdown requested from a
      # normal script worker remains asynchronous so callback descendants belong
      # to the target script rather than the caller.
      #
      # @param context [Symbol] :runtime for ordinary script stops, :shutdown
      #   when the owning Lich process is closing
      # @return [String] script name
      def kill(context: :runtime, async: nil)
        unless VALID_KILL_CONTEXTS.include?(context)
          raise ArgumentError, "invalid script kill context: #{context.inspect}"
        end

        if async.nil?
          shutdown_cleanup = Thread.current.thread_variable_get(CLEANUP_SCRIPT_THREAD_KEY)
          async = context != :shutdown || (!Thread.current.group.equal?(ThreadGroup::Default) && !shutdown_cleanup)
        end
        launch_token = Object.new
        cleanup_thread = nil
        cleanup_released = false
        cleanup_owned = false
        gate_release_failed = false
        start_gate = Queue.new if async
        launch_owner = Thread.current
        source = @kill_source || caller[0..2]
        # Holds off Thread#raise, not Thread#kill. If a kill of the caller
        # stops this block after the claim, the ensure below releases the
        # cleanup thread or runs the cleanup inline, a cleanup thread whose
        # launcher died stops waiting at its gate and runs anyway, and an
        # inline cleanup cut short restarts itself on a new thread. The one gap
        # is a kill between the @kill_requested and @cleanup_started
        # assignments. Nothing between them checks for interrupts as long as
        # the first assignment adds no instance variable, so every script class
        # sets both in initialize. Exception, not Object: an Object mask here
        # would also hold Thread#kill off through the inline cleanup unless
        # __run_kill_cleanup_interruptibly changed with it.
        Thread.handle_interrupt(Exception => :never) do
          begin
            start_cleanup = Script.__send__(:__registry_synchronize) do
              lifecycle_mutex.synchronize do
                next false unless @@running.include?(self)
                if @cleanup_started
                  cleanup_active = @cleanup_launch_pending ||
                                   (@cleanup_thread&.alive? && @cleanup_thread != Thread.current)
                  next false if cleanup_active
                end

                @kill_requested = true
                @cleanup_started = launch_token
                @cleanup_launch_pending = true
                @@stopping << self unless @@stopping.include?(self)
                true
              end
            end
            return @name unless start_cleanup

            if async
              # A new thread inherits the interrupt mask of the thread that
              # creates it: this block's Exception => :never plus any mask the
              # caller holds. Reset it so Timeout works in before_dying, a
              # fallback kill can stop this thread at its gate, and scripts
              # started by before_dying stay killable. Object, not Exception:
              # Thread#kill is not an Exception, so only Object lifts a
              # caller's Object => :never. Inline cleanup runs on the caller's
              # own thread and keeps the caller's kill mask (see
              # __run_kill_cleanup_interruptibly).
              cleanup_thread = Thread.new {
                Thread.handle_interrupt(Object => :immediate) do
                  Script.__send__(:__await_thread_gate, start_gate, launch_owner, true)
                  __run_kill_cleanup(source: source, context: context, record_metrics: true)
                end
              }
              ThreadGroup::Default.add(cleanup_thread)
              __attach_cleanup_worker(cleanup_thread)
              __claim_cleanup_thread(cleanup_thread)
              cleanup_owned = true
              raise ThreadError, 'cleanup thread stopped before ownership transfer' unless cleanup_thread.alive?

              start_gate << true
              cleanup_released = true
            else
              lifecycle_mutex.synchronize { @cleanup_thread = Thread.current }
              cleanup_owned = true
              __run_kill_cleanup_interruptibly(source: source, context: context, record_metrics: false)
            end
          rescue ThreadError => e
            raise unless @cleanup_started.equal?(launch_token)

            cleanup_thread&.kill
            __log_kill_thread_fallback(e)
            __run_kill_cleanup_interruptibly(source: source, context: context, record_metrics: false)
          ensure
            begin
              if async && @cleanup_started.equal?(launch_token) && !cleanup_released
                begin
                  start_gate << true
                rescue Exception # rubocop:disable Lint/RescueException
                  gate_release_failed = true
                  raise
                ensure
                  unless !gate_release_failed && cleanup_owned && cleanup_thread&.alive?
                    cleanup_thread&.kill
                    __run_kill_cleanup_interruptibly(source: source, context: context, record_metrics: false)
                  end
                end
              end
            ensure
              if @cleanup_started.equal?(launch_token)
                executor_abandoned = __finish_cleanup_launch
                kill(:context => context, :async => true) if running? && executor_abandoned
              end
            end
          end
        end

        @name
      end

      # Reports whether this script remains in the running registry.
      #
      # @return [Boolean]
      def running?
        Script.__send__(:__registry_synchronize) { @@running.include?(self) }
      end

      # Reports whether teardown has been requested.
      #
      # @return [Boolean]
      def stopping?
        @kill_requested == true
      end

      def completed_successfully?
        lifecycle_mutex.synchronize { @completed_successfully == true && !@exit_error }
      end

      # Waits for complete script teardown.
      #
      # A script worker cannot join its own script because that worker must
      # return before the script can complete.
      #
      # Without a timeout, this method waits indefinitely.
      #
      # @param timeout [Numeric, nil] maximum seconds to wait, or nil to wait indefinitely
      # @return [Script, nil] this script, or nil when the timeout expires
      # @raise [ThreadError] when called by one of this script's workers
      def join(timeout = nil)
        raise ArgumentError, 'timeout must be non-negative' if timeout && timeout.negative?
        if running? && has_thread?(Thread.current)
          raise ThreadError, 'cannot join the current script from one of its workers'
        end

        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout if timeout
        loop do
          running, cleanup_complete, current_worker = Script.__send__(:__registry_synchronize) do
            lifecycle_mutex.synchronize do
              [
                @@running.include?(self),
                @cleanup_complete == true,
                Array(@stopping_threads).include?(Thread.current)
              ]
            end
          end
          return self if !running && (cleanup_complete || current_worker)

          now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          remaining = deadline - now if deadline
          return nil if remaining && remaining <= 0

          wait_for = remaining ? [remaining, JOIN_WAIT_INTERVAL].min : JOIN_WAIT_INTERVAL
          lifecycle_mutex.synchronize do
            @stopped_condition ||= ConditionVariable.new
            @stopped_condition.wait(lifecycle_mutex, wait_for)
          end
        end
      end

      # Requests teardown and waits for completion.
      #
      # @param context [Symbol] lifecycle context forwarded to {#kill}
      # @param timeout [Numeric, nil] maximum seconds to wait
      # @return [Script, nil] this script, or nil when the timeout expires
      def kill_sync(context: :runtime, timeout: nil)
        if running?
          timeout ? kill(context: context, :async => true) : kill(context: context)
        end
        join(timeout)
      end

      # Adopts a script as a child of this script.
      #
      # @param script [Script] script to adopt
      # @return [Script, nil] the child, or nil when child admission is closed
      def register_child(script)
        return nil unless script

        accepted = pause_monitor.synchronize do
          adopted = child_scripts_mutex.synchronize { __register_child_locked(script) }
          __hold_adopted_child(script) if adopted
          adopted
        end
        unless accepted
          script.kill_sync(context: :runtime, timeout: CHILD_JOIN_TIMEOUT) if script.running?
          return nil
        end

        script
      end

      # Removes a script from this script's children.
      #
      # @param script [Script] child to remove
      # @return [Script] the removed child
      def unregister_child(script)
        # Under the pause monitor, so a child cannot be removed (and perhaps
        # re-adopted the other way round) while a pause is passing through it.
        # The hold goes too: a removed child that is still running must not
        # be unpaused later by this script's {#unpause}.
        pause_monitor.synchronize do
          child_scripts_mutex.synchronize { __unregister_child_locked(script) }
          @paused_children&.delete(script)
        end
        script
      end

      # Returns a snapshot of this script's children.
      #
      # @return [Array<Script>]
      def child_scripts
        child_scripts_mutex.synchronize { Array(@child_scripts).dup }
      end

      # Runs the script cleanup body used by {#kill}.
      #
      # The normal lifecycle path runs this body in a separate cleanup thread,
      # preserving existing return/timing behavior. If Ruby cannot allocate that
      # thread, {#kill} calls this method inline as a degraded fallback so the
      # script is still removed from the registry and at-exit handlers still get
      # a chance to run.
      #
      # Inline fallback cleanup does not record runtime metrics. Thread
      # allocation failure is usually exit pressure or resource exhaustion, not
      # ordinary script churn, and should not pollute the runtime stop bucket.
      #
      # Exception, not Object: this runs on the caller's own thread, so a
      # caller that holds off Thread#kill keeps that guarantee here. Timeout
      # still works in before_dying. The async cleanup thread resets its own
      # mask to Object => :immediate instead (see {#kill}).
      #
      # @param source [Array<String>] caller lines used for external-kill logging
      # @param context [Symbol] kill context, such as :runtime or :shutdown
      # @param record_metrics [Boolean] whether this cleanup can feed runtime metrics
      # @return [void]
      # @api private
      def __run_kill_cleanup_interruptibly(**kwargs)
        Thread.handle_interrupt(Exception => :immediate) do
          __run_kill_cleanup(**kwargs)
        end
      end
      private :__run_kill_cleanup_interruptibly

      def __run_kill_cleanup(source:, context:, record_metrics:)
        # Re-entrancy guard. A die_with cycle (A die_with B and B die_with A, or
        # a self-reference) reached on the inline cleanup path routes Script.kill
        # back to this same instance on the same thread while the outer call
        # still holds @killer_mutex. Re-entering @killer_mutex.synchronize there
        # raises "deadlock; recursive locking" because it is a plain,
        # non-reentrant Mutex. The outer call is already mid-teardown and will
        # finish this script, so the re-entrant request has nothing to do.
        # (Note: we do not swap in a reentrant Monitor -- that would *run* the
        # cleanup body twice over already-nilled state, not skip it.)
        return if @killer_mutex.owned?

        previous_cleanup_script = Thread.current.thread_variable_get(CLEANUP_SCRIPT_THREAD_KEY)
        previous_thread_group = Thread.current.group
        cleanup_thread_group = __cleanup_worker_group
        previous_group_owner = nil
        moved_to_cleanup_group = false
        cleanup_group_error = nil
        move_allowed = previous_thread_group.equal?(ThreadGroup::Default) ||
                       previous_thread_group.equal?(cleanup_thread_group)
        if previous_cleanup_script
          previous_group_owner = previous_cleanup_script
          move_allowed = previous_group_owner.__send__(:__borrow_worker, Thread.current)
        elsif !move_allowed
          previous_group_owner = Script.__send__(:__script_owning_thread_group, previous_thread_group)
          move_allowed = previous_group_owner&.__send__(:__borrow_worker, Thread.current)
        end
        unless move_allowed
          cleanup_group_error = ThreadError.new(
            "cannot establish cleanup ownership for #{@name}: source thread group is not managed"
          )
        end
        if move_allowed
          begin
            RAW_THREAD_GROUP_ADD.bind_call(cleanup_thread_group, Thread.current)
            moved_to_cleanup_group = true
          rescue ThreadError => error
            previous_group_owner&.__send__(:__return_borrowed_worker, Thread.current)
            cleanup_group_error = ThreadError.new(
              "cannot establish cleanup ownership for #{@name}: #{error.message}"
            )
          end
        end
        Thread.current.thread_variable_set(CLEANUP_SCRIPT_THREAD_KEY, self)
        begin
          @killer_mutex.synchronize do
            lifecycle_mutex.synchronize { @cleanup_thread = Thread.current }
            if running?
              instrument_kill = record_metrics && (context != :shutdown) && Script.__send__(:__script_kill_metrics_enabled?)
              started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC) if instrument_kill
              failed = false
              cleanup_body_complete = false
              begin
                __close_child_launch_admission
                stopping_threads = lifecycle_mutex.synchronize do
                  @stopping_threads = __raw_worker_threads.reject { |thread| thread == Thread.current }
                end
                stopping_threads.each { |thread| thread.kill rescue nil }
                children = __wait_for_child_launches
                __stop_children(children, context)
                raise cleanup_group_error if cleanup_group_error

                # Clear pause state before die_with propagation: this cleanup
                # thread identifies as `self` (CLEANUP_SCRIPT_THREAD_KEY), so
                # Script.kill's calling-script pause checkpoint would
                # otherwise wait on a paused script's own teardown to unpause
                # it -- which never happens, deadlocking cleanup and leaving
                # die_with dependents unstopped.
                @paused = false
                @die_with ||= []
                __run_cleanup_queue(@die_with) do |script_name|
                  failed = true unless __run_cleanup_callback do
                    Script.kill(script_name, context: context)
                  end
                end
                @at_exit_procs ||= []
                __run_cleanup_queue(@at_exit_procs) do |callback|
                  failed = true unless __run_cleanup_callback { callback.call }
                end
                # ScriptDeath handlers are individually isolated by the
                # registry and are safe to retry after executor cancellation.
                ScriptDeath.run(self)
                cleanup_body_complete = true
              rescue SystemExit, ScriptError, NoMemoryError, SecurityError, SystemStackError, StandardError => error
                failed = true
                __record_exit_error(error)
                __report_cleanup_error(error)
                cleanup_body_complete = true
              ensure
                begin
                  if instrument_kill && cleanup_body_complete
                    finished_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
                    Script.__send__(
                      :__record_kill_metric,
                      :duration_ms => (finished_at - started_at) * 1000.0,
                      :failed      => failed
                    )
                  end
                ensure
                  __complete_stop(source, context) if cleanup_body_complete
                end
              end
            end
          end
        ensure
          Thread.current.thread_variable_set(CLEANUP_SCRIPT_THREAD_KEY, previous_cleanup_script)
          if moved_to_cleanup_group
            begin
              RAW_THREAD_GROUP_ADD.bind_call(previous_thread_group, Thread.current)
              previous_group_owner&.__send__(:__return_borrowed_worker, Thread.current)
            rescue ThreadError
              begin
                borrowed_group = ThreadGroup.new
                previous_group_owner&.__send__(:__adopt_borrowed_group, borrowed_group)
                RAW_THREAD_GROUP_ADD.bind_call(borrowed_group, Thread.current)
                previous_group_owner&.__send__(:__return_borrowed_worker, Thread.current)
              rescue ThreadError
                nil
              end
            end
          end
          lifecycle_mutex.synchronize do
            @cleanup_thread = nil if @cleanup_thread == Thread.current
            @stopped_condition&.broadcast
          end
        end
      end
      private :__run_kill_cleanup

      def __run_cleanup_queue(queue)
        __restore_cleanup_queue_claim
        loop do
          queued_entry = queue.first
          break unless queued_entry

          entry =
            if queued_entry.is_a?(Array) && queued_entry.first.equal?(CLEANUP_QUEUE_ENTRY_MARKER)
              queued_entry.last
            else
              queued_entry
            end

          claim = {
            :queue            => queue,
            :entry            => entry,
            :queued_entry     => queued_entry,
            :marker           => Object.new,
            :marker_installed => false,
            :dispatched       => false,
            :restored_entry   => [CLEANUP_QUEUE_ENTRY_MARKER, entry]
          }
          @cleanup_queue_claim = claim
          begin
            queue[0] = claim[:marker]
            claim[:marker_installed] = true
            queue.shift
            # Once dispatch is claimed, the entry remains at-most-once even if
            # the cleanup executor is cancelled inside the callback.
            claim[:dispatched] = true
            yield entry
          ensure
            __restore_cleanup_queue_claim
          end
        end
      ensure
        __restore_cleanup_queue_claim
      end
      private :__run_cleanup_queue

      # Holds off Thread#raise, not Thread#kill. Every step checks the queue
      # before it writes, so the restore can run again safely. A kill that
      # stops it partway unwinds through __run_cleanup_queue's ensure, which
      # runs it again, and the next cleanup run starts with it too. Exception,
      # not Object: a repeat run already finishes the work.
      def __restore_cleanup_queue_claim
        Thread.handle_interrupt(Exception => :never) do
          claim = @cleanup_queue_claim
          return unless claim

          unless claim[:dispatched]
            marker_index = claim[:queue].find_index { |entry| entry.equal?(claim[:marker]) }
            restored = claim[:restored_entry]
            restored_index = claim[:queue].find_index { |entry| entry.equal?(restored) }
            queued_index = claim[:queue].find_index { |entry| entry.equal?(claim[:queued_entry]) }
            if marker_index
              claim[:queue][marker_index] = restored
            elsif claim[:marker_installed]
              claim[:queue].unshift(restored) unless restored_index
            elsif !queued_index && !claim[:queue].first.equal?(claim[:entry]) && !restored_index
              claim[:queue].unshift(restored)
            end
          end
          @cleanup_queue_claim = nil if @cleanup_queue_claim.equal?(claim)
        end
      end
      private :__restore_cleanup_queue_claim

      def __run_cleanup_callback
        yield
        true
      rescue SystemExit, ScriptError, NoMemoryError, SecurityError, SystemStackError, StandardError => error
        __record_exit_error(error)
        __report_cleanup_error(error)
        false
      end
      private :__run_cleanup_callback

      def __report_cleanup_error(error)
        respond "--- Lich: error: #{error}"
        Lich.log "error: #{error}\n\t#{error.backtrace.join("\n\t")}"
      end
      private :__report_cleanup_error

      def __launch_child
        launch_token = Object.new
        # Holds off Thread#raise, not Thread#kill. A token left behind by a
        # kill names a dead thread, and __wait_for_child_launches drops those.
        # Exception, not Object: the child's threads start inside the
        # :immediate block below and inherit this mask, so an Object mask
        # here, unless that block changed with it, would make every child
        # script unkillable.
        Thread.handle_interrupt(Exception => :never) do
          begin
            child_scripts_mutex.synchronize do
              return nil if @child_shutdown_started

              @child_launches ||= {}
              @child_launches[launch_token] = Thread.current
            end
            Thread.handle_interrupt(Exception => :immediate) { yield }
          ensure
            child_scripts_mutex.synchronize do
              @child_launches&.delete(launch_token)
              @child_launch_condition&.broadcast
            end
          end
        end
      end
      private :__launch_child

      def __register_child_locked(script)
        return nil if @child_shutdown_started

        script.__send__(:__while_running) do
          __adopt_child_locked(script)
        end
      end
      private :__register_child_locked

      def __adopt_child(script)
        pause_monitor.synchronize do
          adopted = child_scripts_mutex.synchronize { __adopt_child_locked(script) }
          __hold_adopted_child(script) if adopted
          adopted
        end
      end
      private :__adopt_child

      def __adopt_child_locked(script)
        return nil if @child_shutdown_started

        CHILD_RELATIONSHIP_MUTEX.synchronize do
          raise ArgumentError, 'script cannot be its own child' if script.equal?(self)

          ancestor = self
          while ancestor
            raise ArgumentError, 'script child relationship would create a cycle' if ancestor.equal?(script)

            ancestor = ancestor.__send__(:__parent_script)
          end
          current_parent = script.__send__(:__parent_script)
          if current_parent && !current_parent.equal?(self)
            raise ArgumentError, "script already belongs to parent #{current_parent.name}"
          end

          script.__send__(:__set_parent_script, self)
          script.hidden = true if hidden
          script.no_kill_all = true if no_kill_all
          script.no_pause_all = true if no_pause_all
          @child_scripts ||= []
          @child_scripts << script unless @child_scripts.include?(script)
        end
        script
      end
      private :__adopt_child_locked

      def __unregister_child_locked(script)
        CHILD_RELATIONSHIP_MUTEX.synchronize do
          @child_scripts&.delete(script)
          script.__send__(:__set_parent_script, nil) if script.__send__(:__parent_script).equal?(self)
        end
      end
      private :__unregister_child_locked

      def __close_child_launch_admission
        child_scripts_mutex.synchronize do
          @child_shutdown_started = true
        end
      end
      private :__close_child_launch_admission

      def __wait_for_child_launches
        child_scripts_mutex.synchronize do
          if @child_launches
            @child_launches.delete_if { |_token, owner| !owner.alive? }
            @child_launch_condition ||= ConditionVariable.new
            until @child_launches.empty?
              @child_launch_condition.wait(child_scripts_mutex, JOIN_WAIT_INTERVAL)
              @child_launches.delete_if { |_token, owner| !owner.alive? }
            end
          end
          Array(@child_scripts).dup
        end
      end
      private :__wait_for_child_launches

      def __stop_children(children, context)
        return if children.empty?
        # The process-wide shutdown drain already owns every running script.
        # Recursing here would allocate one cleanup thread per child.
        return if context == :shutdown

        children.each do |child|
          child.kill(context: context, async: true) if child.running?
        rescue StandardError => e
          Lich.log("error: failed to stop child script #{child.name}: #{e}") if defined?(Lich) && Lich.respond_to?(:log)
        end

        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + CHILD_JOIN_TIMEOUT
        children.each do |child|
          remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
          break if remaining <= 0

          next if child.join(remaining)

          Lich.log("warning: child script #{child.name} did not stop within #{CHILD_JOIN_TIMEOUT}s") if defined?(Lich) && Lich.respond_to?(:log)
        end
      end
      private :__stop_children

      def child_scripts_mutex
        return @child_scripts_mutex if @child_scripts_mutex

        CHILD_MUTEX_INITIALIZER.synchronize { @child_scripts_mutex ||= Mutex.new }
      end
      private :child_scripts_mutex

      def lifecycle_mutex
        return @lifecycle_mutex if @lifecycle_mutex

        LIFECYCLE_MUTEX_INITIALIZER.synchronize { @lifecycle_mutex ||= Mutex.new }
      end
      private :lifecycle_mutex

      def __parent_script
        @parent_script
      end
      private :__parent_script

      def __set_parent_script(parent)
        @parent_script = parent
      end
      private :__set_parent_script

      # Pauses this script, then its children other than +caller_script+,
      # under {#pause_monitor} so a concurrent {#unpause} cannot run between
      # the two and miss a child. A child adopted but not yet published to
      # the running list is paused too, so it starts paused. Locks are only
      # ever taken parent first, then child; the registry lock is never held
      # while a pause monitor is taken.
      #
      # @param caller_script [Script, nil] the script making the call; never
      #   paused by the cascade
      # @param cascade [Boolean] true when a parent's pause is passing
      #   through; a child already paused on its own is then skipped quietly
      # @return [Boolean] true when this call paused the script
      def __pause(caller_script, cascade: false)
        pause_monitor.synchronize do
          if @paused == true
            respond "--- Lich: #{@name} is already paused." unless cascade
            return false
          end

          __announce_pause_change('paused')
          @paused = true
          # A fresh identity for this pause, so a holder can later tell it
          # apart from any pause made after this one ends (see #release_pause).
          @pause_token = Object.new
          ScriptListFeed.changed!
          # Recorded one at a time, so a cascade cut short (its thread
          # killed) still lets unpause restore the children it reached.
          @paused_children = []
          child_scripts.each do |child|
            next if child.equal?(caller_script) || __exempt_from_pause?(child)

            @paused_children << child if child.__send__(:__pause, caller_script, cascade: true)
          end
        end
        true
      end
      private :__pause

      # Unpauses this script, then the children its {#__pause} paused that
      # are still running and paused.
      #
      # @return [Boolean] true when this call unpaused the script
      def __unpause
        pause_monitor.synchronize do
          unless @paused == true
            respond "--- Lich: #{@name} is not paused."
            return false
          end

          __announce_pause_change('unpaused')
          @paused = false
          @pause_token = nil
          ScriptListFeed.changed!
          held = Array(@paused_children)
          @paused_children = nil
          held.each do |child|
            child.__send__(:__unpause) if child.running? && child.paused?
          end
        end
        true
      end
      private :__unpause

      # Pauses a child just adopted while this script is paused and holds
      # it, as {#__pause} would have, so a child started (or registered)
      # while its parent is paused cannot run on alone. Called under
      # {#pause_monitor}, after the child-list lock is released.
      #
      # @param child [Script] the adopted child
      # @return [void]
      def __hold_adopted_child(child)
        return unless @paused == true
        return if Array(@paused_children).any? { |held| held.equal?(child) }
        return if child.equal?(Script.current_without_pause) || __exempt_from_pause?(child)
        return unless child.__send__(:__pause, nil, cascade: true)

        (@paused_children ||= []) << child
      end
      private :__hold_adopted_child

      # Announces a pause state change. A subscript adopted before it is
      # published has no name yet, so its notice waits for
      # {#__announce_deferred_pause}, which runs once the name is assigned.
      # Called under {#pause_monitor}.
      #
      # @param change [String] 'paused' or 'unpaused'
      # @return [void]
      def __announce_pause_change(change)
        if @name.to_s.empty?
          @pause_notice_deferred = (change == 'paused')
        else
          respond "--- Lich: #{@name} #{change}."
        end
      end
      private :__announce_pause_change

      # Gives the notice {#__announce_pause_change} held back for an unnamed
      # script, if it is still paused. Called once the script has its name,
      # with no registry lock held.
      #
      # @return [void]
      def __announce_deferred_pause
        pause_monitor.synchronize do
          next unless @pause_notice_deferred

          @pause_notice_deferred = false
          respond "--- Lich: #{@name} paused." if @paused == true
        end
      end
      private :__announce_deferred_pause

      # A child that set +no_pause_all+ itself (its parent did not) has opted
      # out of being paused along with other scripts, so a parent's pause
      # leaves it running. A child that only inherited +no_pause_all+ from
      # its parent is paused with it.
      #
      # @param child [Script]
      # @return [Boolean]
      def __exempt_from_pause?(child)
        child.no_pause_all && !no_pause_all
      end
      private :__exempt_from_pause?

      # Drops a child that was unpaused on its own from the children this
      # script's pause is holding, so a later pause of that child by itself
      # is not undone by this script's {#unpause}.
      #
      # @param child [Script]
      # @return [void]
      def __release_held_child(child)
        pause_monitor.synchronize { @paused_children&.delete(child) }
      end
      private :__release_held_child

      # @param child [Script]
      # @return [Boolean] whether this script is paused and its {#pause}
      #   paused +child+
      def __holds_paused_child?(child)
        pause_monitor.synchronize do
          @paused == true && Array(@paused_children).any? { |held| held.equal?(child) }
        end
      end
      private :__holds_paused_child?

      # Serialises {#pause} and {#unpause} on this script. A Monitor, so a
      # respond hook that pauses the same script again cannot deadlock.
      #
      # @return [Monitor]
      def pause_monitor
        return @pause_monitor if @pause_monitor

        CHILD_MUTEX_INITIALIZER.synchronize { @pause_monitor ||= Monitor.new }
      end
      private :pause_monitor

      def __record_exit_error(error)
        lifecycle_mutex.synchronize { @exit_error ||= error }
      end
      private :__record_exit_error

      def __record_successful_exit
        guard = execution_guard_mutex.synchronize { @startup_execution_guard }
        guard&.checkpoint!
        lifecycle_mutex.synchronize { @completed_successfully = true unless @exit_error }
      rescue ScriptExecutionGuard::Interrupted => error
        __record_exit_error(error)
      end
      private :__record_successful_exit

      def __cleanup_complete?
        lifecycle_mutex.synchronize { @cleanup_complete == true }
      end
      private :__cleanup_complete?

      def __register_worker(thread)
        registration = Object.new
        tracked_rejection = false
        accepted = false
        accepted = Script.__send__(:__registry_synchronize) do
          lifecycle_mutex.synchronize do
            if @@running.include?(self) && !@kill_requested
              __raw_add_worker(thread)
              true
            else
              unless thread == Thread.current
                @stopping_threads = (Array(@stopping_threads) + [thread]).uniq
                unless @worker_admission_closed
                  @worker_registrations ||= Set.new
                  @worker_registrations.add(registration)
                  tracked_rejection = true
                end
              end
              false
            end
          end
        end
        accepted
      ensure
        begin
          unless accepted || thread == Thread.current
            begin
              thread.kill
              thread.join unless thread == Thread.current
            rescue StandardError
              nil
            end
          end
        ensure
          if tracked_rejection
            lifecycle_mutex.synchronize do
              @worker_registrations&.delete(registration)
              @stopped_condition&.broadcast
            end
          end
        end
      end
      private :__register_worker

      def __raw_add_worker(thread)
        RAW_THREAD_GROUP_ADD.bind_call(@thread_group, thread)
      end
      private :__raw_add_worker

      def __raw_worker_threads
        groups = [@thread_group, @cleanup_thread_group, *Array(@borrowed_thread_groups)].compact
        group_threads = groups.flat_map { |group| RAW_THREAD_GROUP_LIST.bind_call(group) }
        (group_threads + Array(@borrowed_workers)).uniq
      end
      private :__raw_worker_threads

      def __public_worker_threads
        RAW_THREAD_GROUP_LIST.bind_call(@thread_group).dup
      end
      private :__public_worker_threads

      def __owns_public_thread_group?(group)
        @thread_group.equal?(group)
      end
      private :__owns_public_thread_group?

      def __borrow_worker(thread)
        lifecycle_mutex.synchronize do
          return false if @cleanup_complete

          @borrowed_workers ||= Set.new
          @borrowed_workers.add(thread)
          true
        end
      end
      private :__borrow_worker

      def __return_borrowed_worker(thread)
        lifecycle_mutex.synchronize do
          @borrowed_workers&.delete(thread)
          @stopped_condition&.broadcast
        end
      end
      private :__return_borrowed_worker

      def __adopt_borrowed_group(group)
        lifecycle_mutex.synchronize do
          @borrowed_thread_groups ||= Set.new
          @borrowed_thread_groups.add(group)
          @stopped_condition&.broadcast
        end
      end
      private :__adopt_borrowed_group

      def __attach_startup_worker(thread)
        __raw_add_worker(thread)
        thread
      end
      private :__attach_startup_worker

      def __claim_cleanup_thread(thread)
        lifecycle_mutex.synchronize { @cleanup_thread = thread }
        thread
      end
      private :__claim_cleanup_thread

      def __finish_cleanup_launch
        lifecycle_mutex.synchronize do
          @cleanup_launch_pending = false
          !@cleanup_thread || !@cleanup_thread.alive? || @cleanup_thread == Thread.current
        end
      end
      private :__finish_cleanup_launch

      def __cleanup_worker_group
        lifecycle_mutex.synchronize { @cleanup_thread_group ||= ThreadGroup.new }
      end
      private :__cleanup_worker_group

      def __attach_cleanup_worker(thread)
        RAW_THREAD_GROUP_ADD.bind_call(__cleanup_worker_group, thread)
        thread
      end
      private :__attach_cleanup_worker

      def __worker_threads
        __raw_worker_threads
      end
      private :__worker_threads

      def __enclose_worker_group
        lifecycle_mutex.synchronize { RAW_THREAD_GROUP_ENCLOSE.bind_call(@thread_group) }
        self
      end
      private :__enclose_worker_group

      def __worker_group_enclosed?
        lifecycle_mutex.synchronize { RAW_THREAD_GROUP_ENCLOSED.bind_call(@thread_group) }
      end
      private :__worker_group_enclosed?

      def __managed_thread_group
        lifecycle_mutex.synchronize do
          @thread_group_handle ||= @thread_group.extend(ThreadGroupHandle).__send__(:__attach_script, self)
        end
      end
      private :__managed_thread_group

      def __publish(admitted = false)
        Script.__send__(:__publish_to_registry, :admitted => admitted) do
          Script.__send__(:__registry_synchronize) do
            Script.__send__(:__prune_completed_stops_locked)
            @@running.push(self) unless @@running.include?(self)
          end
        end
        ScriptListFeed.changed!
        self
      end
      private :__publish

      def __publish_generated(prefix, admitted)
        Script.__send__(:__publish_to_registry, :admitted => admitted) do
          Script.__send__(:__registry_synchronize) do
            Script.__send__(:__prune_completed_stops_locked)
            num = '1'
            num.succ! while @@running.any? { |script| script.name == "#{prefix}#{num}" }
            @name = "#{prefix}#{num}"
            @@running.push(self)
          end
        end
        __announce_deferred_pause
        ScriptListFeed.changed!
        self
      end
      private :__publish_generated

      def __while_running
        Script.__send__(:__registry_synchronize) do
          lifecycle_mutex.synchronize do
            return nil unless @@running.include?(self) && !stopping?

            yield
          end
        end
      end
      private :__while_running

      def __discard_startup
        __close_startup_execution_guard
        parent = nil
        Script.__send__(:__registry_synchronize) do
          lifecycle_mutex.synchronize do
            @@running.delete(self)
            @@stopping.delete(self)
            @worker_admission_closed = true
            @cleanup_complete = true
            CHILD_RELATIONSHIP_MUTEX.synchronize do
              parent = @parent_script
              @parent_script = nil
            end
            @stopped_condition&.broadcast
          end
        end
        ScriptListFeed.changed!
        parent&.unregister_child(self)
        self
      end
      private :__discard_startup

      def __complete_stop(source, context)
        begin
          @watchfor = {}
          @downstream_buffer = LimitedArray.new
          @upstream_buffer = LimitedArray.new
          @match_stack_labels = @match_stack_strings = nil
          unless @quiet
            if @killed_externally
              respond("--- Lich: #{@custom ? 'custom/' : ''}#{@name} was killed. (#{source.first})")
            else
              respond("--- Lich: #{@custom ? 'custom/' : ''}#{@name} has exited.")
            end
          end
        ensure
          late_workers = nil
          Script.__send__(:__registry_synchronize) do
            lifecycle_mutex.synchronize do
              late_workers = __raw_worker_threads.reject { |thread| thread == Thread.current }
              @stopping_threads = (Array(@stopping_threads) + late_workers).uniq
              @@running.delete(self)
              @stopped_condition&.broadcast
            end
          end
          ScriptListFeed.changed!
          late_workers.each { |thread| thread.kill rescue nil }
          workers_stopped = __wait_for_worker_shutdown(:wait => context != :shutdown)
          __finalize_stop if workers_stopped
        end
      end
      private :__complete_stop

      def __wait_for_worker_shutdown(wait:)
        loop do
          workers = lifecycle_mutex.synchronize do
            current_workers = __raw_worker_threads
            @stopping_threads = (Array(@stopping_threads) + current_workers).uniq
            @stopping_threads.reject { |thread| thread == Thread.current || thread == @cleanup_thread || !thread.alive? }
          end
          if workers.empty?
            done = lifecycle_mutex.synchronize do
              if !@worker_registrations || @worker_registrations.empty?
                @worker_admission_closed = true
                true
              elsif !wait
                false
              else
                @stopped_condition ||= ConditionVariable.new
                @stopped_condition.wait(lifecycle_mutex)
                nil
              end
            end
            return true if done
            return false if done == false

            next
          end

          workers.each { |thread| thread.kill rescue nil }
          return false unless wait

          workers.each do |thread|
            thread.join
          rescue StandardError => e
            __record_exit_error(e)
            Lich.log("error: worker shutdown failed for #{@name}: #{e.class}: #{e.message}") if defined?(Lich) && Lich.respond_to?(:log)
          end
        end
      end
      private :__wait_for_worker_shutdown

      def __refresh_deferred_stop(context: :shutdown)
        abandoned_cleanup = Script.__send__(:__registry_synchronize) do
          lifecycle_mutex.synchronize do
            if @cleanup_started && !@cleanup_launch_pending && @@running.include?(self) &&
               (!@cleanup_thread || !@cleanup_thread.alive?)
              true
            end
          end
        end
        if abandoned_cleanup
          __run_kill_cleanup(
            :source         => @kill_source || ['abandoned cleanup recovery'],
            :context        => context,
            :record_metrics => false
          )
        end

        should_refresh = Script.__send__(:__registry_synchronize) do
          lifecycle_mutex.synchronize do
            cleanup_active_elsewhere = @cleanup_thread&.alive? && @cleanup_thread != Thread.current
            @cleanup_started && !@cleanup_complete && !@@running.include?(self) && !cleanup_active_elsewhere
          end
        end
        __finalize_stop if should_refresh && __wait_for_worker_shutdown(:wait => false)
      end
      private :__refresh_deferred_stop

      def __finalize_stop
        finalization_mutex = lifecycle_mutex.synchronize { @finalization_mutex ||= Mutex.new }
        finalization_mutex.synchronize do
          return if lifecycle_mutex.synchronize { @cleanup_complete }

          parent = nil
          CHILD_RELATIONSHIP_MUTEX.synchronize { parent = @parent_script }
          parent&.unregister_child(self)
          CHILD_RELATIONSHIP_MUTEX.synchronize { @parent_script = nil }
          __close_startup_execution_guard
          lifecycle_mutex.synchronize do
            @die_with = @at_exit_procs = nil
            @cleanup_complete = true
            @stopped_condition&.broadcast
          end
          Script.__send__(:__discard_completed_stop, self)
        end
      end
      private :__finalize_stop

      # Logs when {#kill} cannot allocate its normal cleanup thread.
      #
      # @param error [ThreadError] allocation failure from `Thread.new`
      # @return [void]
      # @api private
      def __log_kill_thread_fallback(error)
        return unless defined?(Lich) && Lich.respond_to?(:log)

        Lich.log("warning: Script#kill cleanup thread unavailable for #{@name}: #{error.class}: #{error.message}; running cleanup inline")
      end
      private :__log_kill_thread_fallback

      def at_exit(&block)
        if block
          @at_exit_procs.push(block)
          return true
        else
          respond '--- warning: Script.at_exit called with no code block'
          return false
        end
      end

      def clear_exit_procs
        @at_exit_procs.clear
        true
      end

      def exit
        kill
      end

      def exit!
        @at_exit_procs.clear
        kill
      end

      def instance_variable_get(*_a); nil; end

      def instance_eval(*_a); nil; end

      def labels
        @labels
      end

      def thread_group
        __managed_thread_group
      end

      def has_thread?(t)
        __raw_worker_threads.include?(t)
      end

      # Pauses this script and the children it started.
      #
      # Each running child (from {Script.start_child}, {Script.run_child},
      # {Script.subscript} or {#register_child}) is paused too, and passes the
      # pause on to its own children. A child that is already paused is left
      # alone, as is a child that set +no_pause_all+ itself when this script
      # did not, and so is the script making this call: a child that pauses its
      # parent (tendme calling DRC.safe_pause_list from under combat-trainer)
      # keeps running instead of pausing itself. The children this call
      # pauses are remembered, so {#unpause} restores those and no others.
      # Scripts started with {Script.start} or {Script.run} have no parent and
      # are never touched. Setting {#paused=} directly changes this script
      # alone. A caller that needs to undo only its own pause later uses
      # {#acquire_pause} and {#release_pause} instead.
      #
      # @return [Boolean] true when this call paused the script, false when it
      #   was already paused
      def pause
        __pause(Script.current_without_pause)
      end

      # Unpauses this script and the children its {#pause} paused.
      #
      # A child that was unpaused on its own in the meantime (even if paused
      # again since), has stopped, or was removed with {#unregister_child},
      # is skipped. A child that was already
      # paused before this script was paused stays paused.
      #
      # @return [Boolean] true when this call unpaused the script, false when
      #   it was not paused
      def unpause
        return false unless __unpause

        __leave_parent_hold
        true
      end

      # Pauses this script as {#pause} does and returns a token naming this
      # particular pause, for a caller that must later undo only its own
      # pause (DRC.safe_pause_list, for one).
      #
      # Every pause gets a fresh token, and it lapses when the script is
      # unpaused, so a pause made after that (by the user's +;pause+, another
      # script, or a parent's cascade) carries a different one. Hand the
      # token to {#release_pause} to resume the script only while it is
      # still in this pause. The pause and the token are taken together
      # under {#pause_monitor}, so no other pause or unpause can slip in
      # between them.
      #
      # @example Undo only the pause this caller made
      #   token = script.acquire_pause
      #   begin
      #     do_protected_work
      #   ensure
      #     script.release_pause(token)
      #   end
      #
      # @return [Object, nil] an opaque token for this pause, or nil when the
      #   script was already paused (that pause belongs to someone else, so
      #   there is nothing for this caller to release)
      def acquire_pause
        pause_monitor.synchronize do
          __pause(Script.current_without_pause) ? @pause_token : nil
        end
      end

      # Unpauses this script (and the children its pause holds, as {#unpause}
      # does) only when it is still in the pause +token+ names.
      #
      # Returns false and leaves the script alone when the token is nil, the
      # script is not paused (something else already unpaused it), or it is
      # paused under a different token: it was unpaused and paused again
      # since {#acquire_pause}, so the pause it is in now is not the caller's
      # to undo. The check and the unpause run under {#pause_monitor}, so a
      # concurrent pause or unpause cannot land between them. Nothing is
      # announced when the script is left alone.
      #
      # Writing {#paused=} directly bypasses tokens (it neither issues nor
      # clears one), so pair this with {#pause} and {#unpause}, which do.
      #
      # @param token [Object, nil] the token {#acquire_pause} returned
      # @return [Boolean] true when this call unpaused the script
      def release_pause(token)
        return false if token.nil?

        released = pause_monitor.synchronize do
          # Compared from our side, so a caller's object cannot vouch for itself.
          @paused == true && @pause_token.equal?(token) && __unpause
        end
        return false unless released

        __leave_parent_hold
        true
      end

      # Drops this script from the children its parent's pause is holding,
      # after this script was unpaused on its own, so the parent's later
      # {#unpause} cannot undo a fresh pause of this script. Not called under
      # this script's {#pause_monitor}: a parent's monitor is never taken
      # while a child's is held.
      #
      # @return [void]
      def __leave_parent_hold
        __parent_script&.__send__(:__release_held_child, self)
      end
      private :__leave_parent_hold

      # Reports whether this script is paused only because its parent's
      # {#pause} paused it and the parent is still paused.
      #
      # The bare +;unpause+ command skips such a child, so it unpauses the
      # parent (which restores the child) rather than letting the child run
      # on without it.
      #
      # @return [Boolean]
      def paused_by_parent?
        parent = __parent_script
        return false unless parent && paused?

        parent.__send__(:__holds_paused_child?, self)
      end

      def paused?
        @paused
      end

      # Blocks the calling thread until this script is no longer paused (or
      # is exempt via ignore_pause). Extracted so every pause checkpoint --
      # Script.current and any other blocking/mutating call site -- shares
      # one implementation instead of inlining the sleep loop.
      #
      # @return [void]
      # @raise [ScriptExecutionGuard::Interrupted] if an installed policy cancels
      def wait_while_paused!
        unless execution_guard_active?
          sleep 0.2 while paused? and not ignore_pause
          return
        end
        # Guard callbacks may read Script.current. Do not recursively enter the
        # pause loop while collecting those observations; sends still pass the
        # guard at the socket and recursive sends are rejected there.
        guard = execution_guard_mutex.synchronize { @execution_guard }
        return if guard&.checking?

        loop do
          check_execution_guard!
          break unless paused? && !ignore_pause

          Kernel.sleep(EXECUTION_GUARD_POLL_INTERVAL)
        end
      end

      # Attach a named script's launch policy before releasing its worker gate.
      # @param guard [ScriptExecutionGuard] already validated policy
      # @return [void]
      # @api private
      def __install_startup_execution_guard(guard)
        execution_guard_mutex.synchronize do
          raise ArgumentError, 'script already has an execution guard' if @execution_guard

          @execution_guard = @startup_execution_guard = guard
        end
      end
      private :__install_startup_execution_guard

      # Dispose the launch policy only after cleanup and worker termination (or
      # rejected startup), never when the body merely returns or is interrupted.
      # @return [void]
      # @api private
      def __close_startup_execution_guard
        interruption = execution_guard_mutex.synchronize do
          guard = @startup_execution_guard
          return unless guard

          existing_interruption = guard.interruption
          guard.close!
          @execution_guard = nil if @execution_guard.equal?(guard)
          @startup_execution_guard = nil
          existing_interruption
        end
        __record_exit_error(interruption) if interruption
      end
      private :__close_startup_execution_guard

      # Called at native startup admission before reserving a name or creating
      # workers. Read the actual caller, not a requested child's parent option.
      # @return [true] when no active policy prohibits script launches
      # @raise [ScriptExecutionGuard::Interrupted] when explicitly prohibited
      # @api private
      def __check_script_start_allowed!
        guard = execution_guard_mutex.synchronize { @execution_guard }
        guard ? guard.check_script_start! : true
      end
      private :__check_script_start_allowed!

      # Install an opt-in execution policy for this script for the duration of
      # the block. The policy receives nil at cooperative checkpoints, or the
      # immutable raw command (including the client prefix) before a socket write.
      # Only literal true permits continuation. A denial stays cancelled even if
      # a helper rescues the interruption; leaving the scope checks it again.
      #
      # The scope applies to this script's worker threads, not child scripts.
      # Owners must join their workers before leaving it. This is cooperative
      # control, not a sandbox for arbitrary Ruby or a way to undo sent commands.
      #
      # @param callback [Proc] observation-only policy, never a command sender
      # @param allow_script_starts [Boolean] false prohibits native script launches
      #   by this script while the scope is installed; default true is unchanged
      # @yieldparam guard [ScriptExecutionGuard] cancellation handle
      # @return [Object] the block's result when the guard permits completion
      # @raise [ArgumentError] if callback is not a Proc, the block is missing,
      #   or another guard is already installed
      # @raise [ScriptExecutionGuard::Interrupted] if the policy cancels execution
      def with_execution_guard(callback, allow_script_starts: true)
        raise ArgumentError, 'execution guard requires a block' unless block_given?

        guard = ScriptExecutionGuard.new(callback, :allow_script_starts => allow_script_starts)
        execution_guard_mutex.synchronize do
          raise ArgumentError, 'script already has an execution guard' if @execution_guard

          @execution_guard = guard
        end
        begin
          guard.checkpoint!
          result = yield guard
          guard.checkpoint!
          result
        ensure
          guard.close!
          execution_guard_mutex.synchronize { @execution_guard = nil if @execution_guard.equal?(guard) }
        end
      end

      # Check for an installed policy without evaluating or renewing it.
      # @return [Boolean] whether this script currently has a scoped policy
      def execution_guard_active?
        execution_guard_mutex.synchronize { !@execution_guard.nil? }
      end

      # Evaluate the installed policy, preserving any previous cancellation.
      # @param command [String, nil] exact wire command, or nil for a checkpoint
      # @return [true] if no guard is installed or its policy permits continuation
      # @raise [ScriptExecutionGuard::Interrupted] if the installed policy denies
      def check_execution_guard!(command: nil)
        guard = execution_guard_mutex.synchronize { @execution_guard }
        guard ? guard.checkpoint!(command: command) : true
      end

      # Sleep cooperatively while a policy is installed. Native helpers use this
      # instead of one long sleep so cancellation can unwind their ensure blocks.
      #
      # @param seconds [Numeric] finite nonnegative duration in seconds
      # @return [Numeric] requested duration; ordinary scripts retain Kernel.sleep
      # @raise [ArgumentError] if the duration is invalid for the active sleep mode
      # @raise [ScriptExecutionGuard::Interrupted] if the installed policy cancels
      def execution_sleep(seconds)
        return Kernel.sleep(seconds) unless execution_guard_active?

        unless seconds.is_a?(Numeric) && seconds.finite? && seconds >= 0
          raise ArgumentError, 'guarded sleep requires a finite nonnegative duration'
        end
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
        loop do
          check_execution_guard!
          remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
          break if remaining <= 0

          Kernel.sleep([remaining, EXECUTION_GUARD_POLL_INTERVAL].min)
        end
        seconds
      end

      # Obtain this script's lazily initialized policy lock.
      # @return [Mutex] the per-script execution guard lock
      # @api private
      def execution_guard_mutex
        @execution_guard_mutex || EXECUTION_GUARD_MUTEX_INITIALIZER.synchronize { @execution_guard_mutex ||= Mutex.new }
      end
      private :execution_guard_mutex

      def get_next_label
        if !@jump_label
          @current_label = @label_order[@label_order.index(@current_label) + 1]
        else
          if (label = @labels.keys.find { |val| val =~ /^#{@jump_label}$/ })
            @current_label = label
          elsif (label = @labels.keys.find { |val| val =~ /^#{@jump_label}$/i })
            @current_label = label
          elsif (label = @labels.keys.find { |val| val =~ /^labelerror$/i })
            @current_label = label
          else
            @current_label = nil
            return JUMP_ERROR
          end
          @jump_label = nil
          @current_label
        end
      end

      def clear
        @downstream_buffer.clear_snapshot
      end

      def to_s
        @name
      end

      # Read downstream data, observing an installed guard while waiting.
      # @param timeout [Numeric, nil] maximum wait in seconds; nil waits indefinitely
      # @return [String, nil, false] a line, nil on timeout, or false when no
      #   downstream stream is enabled
      # @raise [ScriptExecutionGuard::Interrupted] if the installed policy cancels
      def gets(timeout = nil)
        # fixme: no xml gets
        if @want_downstream or @want_downstream_xml or @want_script_output
          if execution_guard_active?
            deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout.to_f if timeout
            loop do
              check_execution_guard!
              remaining = deadline && deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)

              # Like LimitedArray#wait_shift, an expired timeout still permits
              # reading an already-buffered line. Zero only prevents waiting.
              interval = remaining ? [[remaining, 0].max, EXECUTION_GUARD_POLL_INTERVAL].min : EXECUTION_GUARD_POLL_INTERVAL
              line = @downstream_buffer.wait_shift(interval)
              unless line.nil?
                check_execution_guard!
                return line
              end
              if deadline && Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
                check_execution_guard!
                return nil
              end
            end
          else
            @downstream_buffer.wait_shift(timeout)
          end
        else
          echo 'this script is set as unique but is waiting for game data...'
          execution_sleep 2
          false
        end
      end

      # Read buffered downstream data without waiting for another line.
      # @return [String, nil, false] a line, nil when empty, or false when no
      #   downstream stream is enabled
      # @raise [ScriptExecutionGuard::Interrupted] if the installed policy cancels
      def gets?
        check_execution_guard!
        if @want_downstream or @want_downstream_xml or @want_script_output
          line = @downstream_buffer.try_shift
          check_execution_guard!
          line
        else
          echo 'this script is set as unique but is waiting for game data...'
          execution_sleep 2
          false
        end
      end

      # Wait for upstream data with cooperative cancellation when guarded.
      # @return [String, nil] the shifted line, or nil if another reader consumed it
      # @raise [ScriptExecutionGuard::Interrupted] if the installed policy cancels
      def upstream_gets
        if execution_guard_active?
          check_execution_guard!
          execution_sleep(EXECUTION_GUARD_POLL_INTERVAL) while @upstream_buffer.empty?
          check_execution_guard!
          line = @upstream_buffer.shift
          check_execution_guard!
          return line
        end

        sleep 0.05 while @upstream_buffer.empty?
        @upstream_buffer.shift
      end

      # Read upstream data without waiting for another line.
      # @return [String, nil] the shifted line, or nil when none is available
      # @raise [ScriptExecutionGuard::Interrupted] if the installed policy cancels
      def upstream_gets?
        if execution_guard_active?
          check_execution_guard!
          line = @upstream_buffer.empty? ? nil : @upstream_buffer.shift
          check_execution_guard!
          return line
        end

        if @upstream_buffer.empty?
          nil
        else
          @upstream_buffer.shift
        end
      end

      # Wait for private script data with cooperative cancellation when guarded.
      # @return [String, nil] the shifted line, or nil if another reader consumed it
      # @raise [ScriptExecutionGuard::Interrupted] if the installed policy cancels
      def unique_gets
        if execution_guard_active?
          check_execution_guard!
          execution_sleep(EXECUTION_GUARD_POLL_INTERVAL) while @unique_buffer.empty?
          check_execution_guard!
          line = @unique_buffer.shift
          check_execution_guard!
          return line
        end

        sleep 0.05 while @unique_buffer.empty?
        @unique_buffer.shift
      end

      # Read private script data without waiting for another line.
      # @return [String, nil] the shifted line, or nil when none is available
      # @raise [ScriptExecutionGuard::Interrupted] if the installed policy cancels
      def unique_gets?
        if execution_guard_active?
          check_execution_guard!
          line = @unique_buffer.empty? ? nil : @unique_buffer.shift
          check_execution_guard!
          return line
        end

        if @unique_buffer.empty?
          nil
        else
          @unique_buffer.shift
        end
      end

      def safe?
        @safe
      end

      def feedme_upstream
        @want_upstream = !@want_upstream
      end

      def match_stack_add(label, string)
        @match_stack_labels.push(label)
        @match_stack_strings.push(string)
      end

      def match_stack_clear
        @match_stack_labels.clear
        @match_stack_strings.clear
      end

      def custom?
        @custom
      end
    end

    class SubScript < Script
      # Starts an anonymous script backed by a Ruby block.
      #
      # @param parent [Script, nil] owning script
      # @param quiet [Boolean] suppress lifecycle messages
      # @yield block executed by the new script
      # @return [SubScript, false] the new script, or false when startup
      #   admission is closed or the parent refuses adoption
      def SubScript.start(parent: Script.current, quiet: true, &block)
        raise ArgumentError, 'a block is required' unless block

        startup_reservation = Object.new
        begin
          startup_status = Script.__send__(:__begin_start, startup_reservation)
          return false if startup_status == :shutdown

          starter = proc do
            new_script = SubScript.new(:quiet => quiet, :publish => false)
            start_gate = Queue.new
            setup_complete = false
            launcher_thread = Thread.current
            gate_release_failed = false
            begin
              new_thread = Thread.new {
                begin
                  next unless Script.__send__(:__await_thread_gate, start_gate, launcher_thread, false)

                  script = new_script
                  if Script.current
                    Thread.current.priority = 1
                    respond("--- Lich: #{script.name} active.") unless script.quiet
                    Script.__send__(
                      :__execute,
                      script,
                      :on_error => proc { |error| Script.__send__(:__report_subscript_error, error) },
                      &block
                    )
                  else
                    respond '--- Lich: failed to start subscript'
                  end
                ensure
                  new_script.kill if new_script.running? && !new_script.stopping?
                end
              }
              new_script.__send__(:__attach_startup_worker, new_thread)
              next false if parent && !parent.__send__(:__adopt_child, new_script)

              new_script.__send__(:__publish, true)
              setup_complete = true
            ensure
              # Holds off Thread#raise, not Thread#kill. Recovery from a kill
              # of the launcher is the same as in Script.start: the worker
              # exits at its gate and kills a published script. A child left
              # adopted but unpublished costs the dying parent one
              # CHILD_JOIN_TIMEOUT wait. Exception, not Object: nothing here
              # needs protecting from a kill.
              Thread.handle_interrupt(Exception => :never) do
                begin
                  start_gate << setup_complete
                rescue Exception # rubocop:disable Lint/RescueException
                  gate_release_failed = true
                  raise
                ensure
                  unless setup_complete && !gate_release_failed
                    new_thread&.kill
                    new_thread&.join
                    parent.unregister_child(new_script) if parent
                    new_script.__send__(:__discard_startup)
                  end
                end
              end
            end
            new_script
          end

          if parent
            parent.__send__(:__launch_child, &starter) || false
          else
            starter.call
          end
        ensure
          Script.__send__(:__finish_start, startup_reservation)
        end
      end

      # SubScript has no source file or eval string, so it initializes only the
      # runtime state shared by ordinary scripts.
      # rubocop:disable Lint/MissingSuper
      def initialize(quiet: true, publish: true)
        @custom = false
        @vars = []
        @downstream_buffer = LimitedArray.new
        @downstream_buffer.max_size = 400
        @killer_mutex = Mutex.new
        @want_downstream = true
        @want_downstream_xml = false
        @want_script_output = false
        @upstream_buffer = LimitedArray.new
        @want_upstream = false
        @unique_buffer = LimitedArray.new
        @at_exit_procs = []
        @watchfor = {}
        @hidden = false
        @paused = false
        @silent = false
        @quiet = quiet
        @safe = false
        @no_echo = false
        @thread_group = ThreadGroup.new
        @die_with = []
        @no_pause_all = false
        @no_kill_all = false
        @match_stack_labels = []
        @match_stack_strings = []
        @killed_externally = false
        @kill_source = nil
        @kill_requested = false
        @cleanup_started = false
        @completed_successfully = false
        @ignore_pause = false
        __publish if publish
      end

      def __publish(admitted = false)
        __publish_generated('subscript', admitted)
      end
      private :__publish
      # rubocop:enable Lint/MissingSuper
    end

    class ExecScript < Script
      attr_reader :cmd_data

      def ExecScript.start(cmd_data, options = {})
        options = { :quiet => true } if options == true
        startup_reservation = Object.new
        begin
          startup_status = Script.__send__(:__begin_start, startup_reservation)
          return false if startup_status == :shutdown

          new_script = ExecScript.new(cmd_data, options.merge(:publish => false))
          start_gate = Queue.new
          setup_complete = false
          launcher_thread = Thread.current
          gate_release_failed = false
          begin
            new_thread = Thread.new {
              begin
                next unless Script.__send__(:__await_thread_gate, start_gate, launcher_thread, false)

                script = new_script
                if Script.current
                  Thread.current.priority = 1
                  respond("--- Lich: #{script.name} active.") unless script.quiet
                  Script.__send__(
                    :__execute,
                    script,
                    :on_error => proc { |error| Script.__send__(:__report_exec_error, error) }
                  ) do
                    script_binding = TRUSTED_SCRIPT_BINDING.call
                    eval('script = Script.current', script_binding, script.name.to_s)
                    eval(cmd_data, script_binding, script.name.to_s)
                  end
                else
                  respond 'start_exec_script screwed up...'
                end
              ensure
                new_script.kill if new_script.running? && !new_script.stopping?
              end
            }
            new_script.__send__(:__attach_startup_worker, new_thread)
            new_script.__send__(:__publish, true)
            setup_complete = true
          ensure
            # Holds off Thread#raise, not Thread#kill. If a kill of the
            # launcher stops this block early, the worker finds the launcher
            # dead at its gate and exits; its own ensure kills the script if it
            # was published, and the outer ensure releases the reservation.
            # Exception, not Object: nothing here needs protecting from a kill.
            Thread.handle_interrupt(Exception => :never) do
              begin
                start_gate << setup_complete
              rescue Exception # rubocop:disable Lint/RescueException
                gate_release_failed = true
                raise
              ensure
                unless setup_complete && !gate_release_failed
                  new_thread&.kill
                  new_thread&.join
                  new_script.__send__(:__discard_startup)
                end
              end
            end
          end
          new_script
        ensure
          Script.__send__(:__finish_start, startup_reservation)
        end
      end

      # FIXME: when modernized, ensure proper use of variables and init of parent class
      # rubocop:disable Lint/MissingSuper
      def initialize(cmd_data, flags = Hash.new)
        @cmd_data = cmd_data
        @custom = false
        @vars = Array.new
        @downstream_buffer = LimitedArray.new
        @downstream_buffer.max_size = 400
        @killer_mutex = Mutex.new
        @want_downstream = true
        @want_downstream_xml = false
        @upstream_buffer = LimitedArray.new
        @want_upstream = false
        @at_exit_procs = Array.new
        @watchfor = Hash.new
        @hidden = false
        @paused = false
        @silent = false
        if flags[:quiet].nil?
          @quiet = false
        else
          @quiet = flags[:quiet]
        end
        @safe = false
        @no_echo = false
        @thread_group = ThreadGroup.new
        @unique_buffer = LimitedArray.new
        @die_with = Array.new
        @no_pause_all = false
        @no_kill_all = false
        @match_stack_labels = Array.new
        @match_stack_strings = Array.new
        @name_prefix = flags[:name] || 'exec'
        @killed_externally = false
        @kill_source = nil
        @kill_requested = false
        @cleanup_started = false
        @completed_successfully = false
        @ignore_pause = false
        __publish if flags.fetch(:publish, true)
      end
      # rubocop:enable Lint/MissingSuper

      def __publish(admitted = false)
        __publish_generated(@name_prefix, admitted)
      end
      private :__publish

      def get_next_label
        echo 'goto labels are not available in exec scripts.'
        nil
      end
    end

    class WizardScript < Script
      # FIXME: when modernized, ensure proper use of variables and init of parent class
      # Reads gzip first, then plain text. Only a failed plain fallback records
      # an exit error; the empty body still uses normal lifecycle cleanup.
      #
      # @param file_name [String] Wizard script path
      # @param cli_vars [Array, String] script arguments
      # @param publish [Boolean] whether to publish immediately
      # rubocop:disable Lint/MissingSuper
      # rubocop:disable Lint/UselessAssignment
      # rubocop:disable Lint/InterpolationCheck
      def initialize(file_name, cli_vars = [], publish = true)
        @name = /.*[\/\\]+([^\.]+)\./.match(file_name).captures.first
        @file_name = file_name
        @vars = Array.new
        @killer_mutex = Mutex.new
        unless cli_vars.empty?
          if cli_vars.is_a?(String)
            cli_vars = cli_vars.split(' ')
          end
          cli_vars.each_index { |idx| @vars[idx + 1] = cli_vars[idx] }
          @vars[0] = @vars[1..-1].join(' ')
          cli_vars = nil
        end
        if @vars.first =~ /^quiet$/i
          @quiet = true
          @vars.shift
        else
          @quiet = false
        end
        @downstream_buffer = LimitedArray.new
        @downstream_buffer.max_size = 400
        @want_downstream = true
        @want_downstream_xml = false
        @upstream_buffer = LimitedArray.new
        @want_upstream = false
        @unique_buffer = LimitedArray.new
        @at_exit_procs = Array.new
        @patchfor = Hash.new
        @die_with = Array.new
        @paused = false
        @hidden = false
        @no_pause_all = false
        @no_kill_all = false
        @silent = false
        @safe = false
        @no_echo = false
        @match_stack_labels = Array.new
        @match_stack_strings = Array.new
        @label_order = Array.new
        @labels = Hash.new
        # Defined up front, as in the other script classes, so Script#kill
        # only reassigns them and never adds an instance variable between
        # its two lifecycle assignments.
        @kill_requested = false
        @cleanup_started = false
        data = []
        begin
          Zlib::GzipReader.open(file_name) { |f| data = f.readlines.collect { |line| line.chomp } }
        rescue StandardError
          begin
            File.open(file_name) { |f| data = f.readlines.collect { |line| line.chomp } }
          rescue StandardError => error
            data = []
            __record_exit_error(error)
            respond "--- Lich: error reading script file (#{file_name}): #{error}"
          end
        end
        @quiet = true if data[0] =~ /^[\t\s]*#?[\t\s]*(?:quiet|hush)$/i

        counter_action = {
          'add'      => '+',
          'sub'      => '-',
          'subtract' => '-',
          'multiply' => '*',
          'divide'   => '/',
          'set'      => ''
        }

        setvars = Array.new
        data.each { |line| setvars.push($1) if line =~ /[\s\t]*setvariable\s+([^\s\t]+)[\s\t]/i and not setvars.include?($1) }
        has_counter = data.find { |line| line =~ /%c/i }
        has_save = data.find { |line| line =~ /%s/i }
        has_nextroom = data.find { |line| line =~ /nextroom/i }

        fixstring = proc { |str|
          while not setvars.empty? and str =~ /%(#{setvars.join('|')})%/io
            str.gsub!('%' + $1 + '%', '#{' + $1.downcase + '}')
          end
          str.gsub!(/%c(?:%)?/i, '#{c}')
          str.gsub!(/%s(?:%)?/i, '#{sav}')
          while str =~ /%([0-9])(?:%)?/
            str.gsub!(/%#{$1}(?:%)?/, '#{script.vars[' + $1 + ']}')
          end
          str
        }

        fixline = proc { |line|
          if line =~ /^[\s\t]*[A-Za-z0-9_\-']+:/i
            line = line.downcase.strip
          elsif line =~ /^([\s\t]*)counter\s+(add|sub|subtract|divide|multiply|set)\s+([0-9]+)/i
            line = "#{$1}c #{counter_action[$2]}= #{$3}"
          elsif line =~ /^([\s\t]*)counter\s+(add|sub|subtract|divide|multiply|set)\s+(.*)/i
            indent, action, arg = $1, $2, $3
            line = "#{indent}c #{counter_action[action]}= #{fixstring.call(arg.inspect)}.to_i"
          elsif line =~ /^([\s\t]*)save[\s\t]+"?(.*?)"?[\s\t]*$/i
            indent, arg = $1, $2
            line = "#{indent}sav = #{fixstring.call(arg.inspect)}"
          elsif line =~ /^([\s\t]*)echo[\s\t]+(.+)/i
            indent, arg = $1, $2
            line = "#{indent}echo #{fixstring.call(arg.inspect)}"
          elsif line =~ /^([\s\t]*)waitfor[\s\t]+(.+)/i
            indent, arg = $1, $2
            line = "#{indent}waitfor #{fixstring.call(Regexp.escape(arg).inspect.gsub("\\\\ ", ' '))}"
          elsif line =~ /^([\s\t]*)put[\s\t]+\.(.+)$/i
            indent, arg = $1, $2
            if arg.include?(' ')
              line = "#{indent}start_script(#{Regexp.escape(fixstring.call(arg.split[0].inspect))}, #{fixstring.call(arg.split[1..-1].join(' ').scan(/"[^"]+"|[^"\s]+/).inspect)})\n#{indent}exit"
            else
              line = "#{indent}start_script(#{Regexp.escape(fixstring.call(arg.inspect))})\n#{indent}exit"
            end
          elsif line =~ /^([\s\t]*)put[\s\t]+;(.+)$/i
            indent, arg = $1, $2
            if arg.include?(' ')
              line = "#{indent}start_script(#{Regexp.escape(fixstring.call(arg.split[0].inspect))}, #{fixstring.call(arg.split[1..-1].join(' ').scan(/"[^"]+"|[^"\s]+/).inspect)})"
            else
              line = "#{indent}start_script(#{Regexp.escape(fixstring.call(arg.inspect))})"
            end
          elsif line =~ /^([\s\t]*)(put|move)[\s\t]+(.+)/i
            indent, cmd, arg = $1, $2, $3
            line = "#{indent}waitrt?\n#{indent}clear\n#{indent}#{cmd.downcase} #{fixstring.call(arg.inspect)}"
          elsif line =~ /^([\s\t]*)goto[\s\t]+(.+)/i
            indent, arg = $1, $2
            line = "#{indent}goto #{fixstring.call(arg.inspect).downcase}"
          elsif line =~ /^([\s\t]*)waitforre[\s\t]+(.+)/i
            indent, arg = $1, $2
            line = "#{indent}waitforre #{arg}"
          elsif line =~ /^([\s\t]*)pause[\s\t]*(.*)/i
            indent, arg = $1, $2
            arg = '1' if arg.empty?
            arg = '0' + arg.strip if arg.strip =~ /^\.[0-9]+$/
            line = "#{indent}pause #{arg}"
          elsif line =~ /^([\s\t]*)match[\s\t]+([^\s\t]+)[\s\t]+(.+)/i
            indent, label, arg = $1, $2, $3
            line = "#{indent}match #{fixstring.call(label.inspect).downcase}, #{fixstring.call(Regexp.escape(arg).inspect.gsub("\\\\ ", ' '))}"
          elsif line =~ /^([\s\t]*)matchre[\s\t]+([^\s\t]+)[\s\t]+(.+)/i
            indent, label, regex = $1, $2, $3
            line = "#{indent}matchre #{fixstring.call(label.inspect).downcase}, #{regex}"
          elsif line =~ /^([\s\t]*)setvariable[\s\t]+([^\s\t]+)[\s\t]+(.+)/i
            indent, var, arg = $1, $2, $3
            line = "#{indent}#{var.downcase} = #{fixstring.call(arg.inspect)}"
          elsif line =~ /^([\s\t]*)deletevariable[\s\t]+(.+)/i
            line = "#{$1}#{$2.downcase} = nil"
          elsif line =~ /^([\s\t]*)(wait|nextroom|exit|echo)\b/i
            line = "#{$1}#{$2.downcase}"
          elsif line =~ /^([\s\t]*)matchwait\b/i
            line = "#{$1}matchwait"
          elsif line =~ /^([\s\t]*)if_([0-9])[\s\t]+(.*)/i
            indent, num, _stuff = $1, $2, $3
            line = "#{indent}if script.vars[#{num}]\n#{indent}\t#{fixline.call($3)}\n#{indent}end"
          elsif line =~ /^([\s\t]*)shift\b/i
            line = "#{$1}script.vars.shift"
          else
            respond "--- Lich: unknown line: #{line}"
            line = '#' + line
          end
        }

        lich_block = false

        data.each_index { |idx|
          if lich_block
            if data[idx] =~ /\}[\s\t]*LICH[\s\t]*$/
              data[idx] = data[idx].sub(/\}[\s\t]*LICH[\s\t]*$/, '')
              lich_block = false
            else
              next
            end
          elsif data[idx] =~ /^[\s\t]*#|^[\s\t]*$/
            next
          elsif data[idx] =~ /^[\s\t]*LICH[\s\t]*\{/
            data[idx] = data[idx].sub(/LICH[\s\t]*\{/, '')
            if data[idx] =~ /\}[\s\t]*LICH[\s\t]*$/
              data[idx] = data[idx].sub(/\}[\s\t]*LICH[\s\t]*$/, '')
            else
              lich_block = true
            end
          else
            data[idx] = fixline.call(data[idx])
          end
        }

        if has_counter or has_save or has_nextroom
          data.each_index { |idx|
            next if data[idx] =~ /^[\s\t]*#/

            data.insert(idx, '')
            data.insert(idx, 'c = 0') if has_counter
            data.insert(idx, "sav = Settings['sav'] || String.new\nbefore_dying { Settings['sav'] = sav }") if has_save
            data.insert(idx, "def nextroom\n\troom_count = XMLData.room_count\n\twait_while { room_count == XMLData.room_count }\nend") if has_nextroom
            data.insert(idx, '')
            break
          }
        end

        @current_label = '~start'
        @labels[@current_label] = String.new
        @label_order.push(@current_label)
        for line in data
          if line =~ /^([\d_\w]+):$/
            @current_label = $1
            @label_order.push(@current_label)
            @labels[@current_label] = String.new
          else
            @labels[@current_label] += "#{line}\n"
          end
        end
        data = nil
        @current_label = @label_order[0]
        @thread_group = ThreadGroup.new
        __publish if publish
        # return self
      end
      # rubocop:enable Lint/InterpolationCheck
      # rubocop:enable Lint/UselessAssignment
      # rubocop:enable Lint/MissingSuper
    end
  end
end
