# frozen_string_literal: true

module Lich
  module Common
    # Redacts startup credentials once the login sequence no longer needs them.
    #
    # Lich keeps startup credentials where a running script can read them:
    # +@launch_data+ and +@argv_options+ are instance variables on the top-level
    # +main+ object, and +ARGV+ is a global constant. All three outlive login, so
    # both the eaccess key and the account password stay readable for the rest of
    # the session. Both are live credentials: the key is not single-use and stays
    # valid for some period after issue, so a key read hours into a session may
    # still be usable.
    #
    # Values are overwritten in place rather than reassigned because other
    # objects hold references to the same Array, Hash, and String instances (the
    # login GUI keeps the launch data array; the argv option pipeline threads one
    # options hash through three stages). Replacing a container would leave those
    # references pointing at unscrubbed copies.
    #
    # Scope: this closes script-readable and log-readable paths. It does not
    # guarantee the bytes are gone from process memory. Earlier copies may
    # survive in socket write buffers, in a spawned frontend's argv, or in
    # unreclaimed heap.
    module CredentialScrub
      # Replacement text for a redacted value.
      REDACTED = '[scrubbed]'

      # launch_data entry holding the eaccess key.
      LAUNCH_DATA_SECRET = /\AKEY=/i

      # argv entries of the form --flag=secret (or +-mp=secret+, for the same
      # flags {ARGV_SECRET_FLAG} covers). Deliberately excludes --account=,
      # which is an account identifier rather than a credential.
      #
      # +/m+ lets the value span a line break: a launcher that reads the
      # password from a file without trimming it passes +--password=VALUE\n+,
      # which the argv parser's +/^--password=(.+)$/+ still accepts. The match
      # is anchored to one argv entry, so it cannot reach a neighbour.
      ARGV_SECRET = /\A((?:--(?:password|master-password)|-mp)=)(.+)\z/im

      # argv flags that take their secret as the next entry instead
      # (+--password VALUE+, +--master-password VALUE+, +-mp VALUE+, or a
      # stray space after the equals sign, +--password= VALUE+). Lich parses
      # none of them for a session, and --change-encryption-mode refuses
      # +--master-password+ and +-mp+, but a user who types one has still put
      # a password on the command line, so it is treated like {ARGV_SECRET}.
      ARGV_SECRET_FLAG = /\A(?:--password|--master-password|-mp)=?\z/i

      # argv_options keys holding reusable credentials.
      OPTION_SECRET_KEYS = [:password].freeze

      class << self
        # Overwrites the KEY= entry of a launch data array in place.
        #
        # @param launch_data [Array<String>, nil] launch lines; nil is tolerated
        #   because direct host/port and --pipe startups never build one
        # @return [Integer] number of entries rewritten
        def scrub_launch_data!(launch_data)
          return 0 unless launch_data.is_a?(Array)

          scrubbed = 0
          launch_data.each_with_index do |line, index|
            next unless line.is_a?(String) && line.match?(LAUNCH_DATA_SECRET)

            scrubbed += 1 if overwrite(launch_data, index, "KEY=#{REDACTED}")
          end
          scrubbed
        end

        # Overwrites secret-bearing argv values in place, preserving the flag
        # prefix so later ARGV.include? and ARGV.find checks behave unchanged.
        # A +--+ option is never taken for a bare flag's value (see
        # {each_argv_secret}), so no option those checks look for is rewritten.
        #
        # @param argv [Array<String>, nil] argument vector, normally ARGV
        # @return [Integer] number of entries rewritten
        def scrub_argv!(argv)
          return 0 unless argv.is_a?(Array)

          scrubbed = 0
          each_argv_secret(argv) do |_flag_index, value_index, prefix|
            scrubbed += 1 if overwrite(argv, value_index, "#{prefix}#{REDACTED}")
          end
          scrubbed
        end

        # Returns a copy of argv with secret values masked, without touching the
        # input. Use this where the real argv must still be used for its
        # original purpose (e.g. exec) but a redacted form is needed for
        # something incidental to that purpose, such as a log line.
        #
        # Unlike {scrub_argv!}, this never mutates: reconnect logs its exec
        # argv while also passing the same, unredacted array to +exec+, so an
        # in-place scrub here would strip the real password before the process
        # replacement that needs it.
        #
        # @param argv [Array<String>, nil] argument vector to redact
        # @return [Array<String>] a new array; entries that carry no secret
        #   (see {each_argv_secret}) are unchanged. Returns an empty array for
        #   nil or non-Array input.
        def redact_argv(argv)
          return [] unless argv.is_a?(Array)

          redacted = argv.dup
          each_argv_secret(argv) do |_flag_index, value_index, prefix|
            redacted[value_index] = "#{prefix}#{REDACTED}"
          end
          redacted
        end

        # Returns a copy of argv with every secret-bearing argument left out:
        # a +--password=VALUE+ entry, or a bare secret flag together with the
        # value that follows it. Use this where the arguments are handed on to
        # something that must not hold the secret at all, not even masked,
        # such as the relaunch a gem repair writes to disk and puts on a child
        # process's command line (see Lich::GemCheck.relaunch_arguments).
        #
        # Nothing a session needs is lost: +--password=+ is parsed into the
        # argv options but never read back (a session logs in from its saved
        # entry), and the bare flags are not session options at all.
        #
        # @param argv [Array<String>, nil] argument vector to filter
        # @return [Array<String>] a new array without the secret-bearing
        #   entries; the others keep their order. Returns an empty array for
        #   nil or non-Array input.
        #
        # @example
        #   CredentialScrub.without_secrets(['--login', 'Char', '--password=x', '-mp', 'y', '--gemstone'])
        #   # => ["--login", "Char", "--gemstone"]
        def without_secrets(argv)
          return [] unless argv.is_a?(Array)

          dropped = []
          each_argv_secret(argv, include_bare: true) do |flag_index, value_index, _prefix|
            dropped.concat((flag_index..value_index).to_a)
          end
          argv.reject.with_index { |_arg, index| dropped.include?(index) }
        end

        # Overwrites secret values in an options hash in place.
        #
        # @param options [Hash, nil] the argv options hash
        # @return [Array<Symbol>] keys that were rewritten
        def scrub_options!(options)
          return [] unless options.is_a?(Hash)

          OPTION_SECRET_KEYS.select do |key|
            value = options[key]
            next false unless value.is_a?(String)

            overwrite(options, key, REDACTED)
          end
        end

        # Overwrites a file's contents and removes it. Never raises.
        #
        # Overwrite-then-delete is best effort: copy-on-write, journaling, and
        # flash translation layers may retain the original blocks. The retry loop
        # exists because Windows refuses deletion while a spawned frontend still
        # holds the file open.
        #
        # @param path [String, nil] file to remove
        # @param attempts [Integer] delete attempts before giving up
        # @return [Boolean] true when the file is gone
        def shred_file(path, attempts: 3)
          path = path.to_s
          return false if path.empty?

          overwrite_contents(path)
          attempts.times do |attempt|
            begin
              File.delete(path) if File.exist?(path)
              return true unless File.exist?(path)
            rescue StandardError
              nil
            end
            sleep 0.05 unless attempt == attempts - 1
          end
          !File.exist?(path)
        rescue StandardError
          false
        end

        private

        # The one definition of which argv entries carry a secret, shared by
        # {scrub_argv!}, {redact_argv} and {without_secrets}. Yields once per
        # secret:
        # - +--password=VALUE+ (see {ARGV_SECRET}): the entry's own index as
        #   both indices, and the +--password=+ prefix a mask keeps.
        # - a bare flag (see {ARGV_SECRET_FLAG}): the flag's index, the index
        #   of the value after it, and an empty prefix. The next entry is the
        #   value unless it is a +--+ option or another bare secret flag: an
        #   empty, unquoted +--password $PW+ must not swallow the option after
        #   it (the post-login scrub would rewrite a flag later ARGV checks
        #   read, and the relaunch would lose it), and in +-mp -mp VALUE+ the
        #   value belongs to the second flag. A value with a single leading
        #   "-" is still taken, so such a password is not left behind; the
        #   cost is that an empty value followed by a single-dash option
        #   takes that option for the password.
        # A bare flag with no value carries no secret; it is yielded (flag
        # index as both indices, nil prefix) only with +include_bare+, for
        # {without_secrets}, which drops it as well.
        #
        # @param argv [Array] argument vector; non-String entries are skipped
        # @param include_bare [Boolean] also yield a bare flag with no value
        # @yieldparam flag_index [Integer] index of the flag, or of the
        #   +--flag=VALUE+ entry
        # @yieldparam value_index [Integer] index of the entry holding the value
        # @yieldparam prefix [String, nil] text a mask keeps before the value
        # @return [void]
        def each_argv_secret(argv, include_bare: false)
          index = 0
          while index < argv.length
            arg = argv[index]
            if arg.is_a?(String) && (match = ARGV_SECRET.match(arg))
              yield index, index, match[1]
            elsif arg.is_a?(String) && ARGV_SECRET_FLAG.match?(arg)
              if bare_flag_value?(argv[index + 1])
                yield index, index + 1, ''
                index += 1
              elsif include_bare
                yield index, index, nil
              end
            end
            index += 1
          end
        end

        # Whether the entry after a bare secret flag is that flag's value
        # (see {each_argv_secret}).
        #
        # @param candidate [Object] the next argv entry, or nil at the end
        # @return [Boolean]
        def bare_flag_value?(candidate)
          candidate.is_a?(String) && !candidate.start_with?('--') && !ARGV_SECRET_FLAG.match?(candidate)
        end

        # Rewrites container[key], mutating the existing String when possible so
        # that other holders of that String also lose the secret. Works for both
        # Array indices and Hash keys.
        #
        # @return [Boolean] true when the value changed
        def overwrite(container, index, value)
          current = container[index]
          return false if current == value

          begin
            current.replace(value)
          rescue FrozenError
            container[index] = value
          end
          true
        end

        # @return [void]
        def overwrite_contents(path)
          return unless File.file?(path)

          size = File.size(path)
          return if size.zero?

          File.open(path, 'r+b') do |file|
            file.write("\x00" * size)
            file.flush
            file.fsync
          end
        rescue StandardError, NotImplementedError
          nil
        end
      end
    end
  end
end
