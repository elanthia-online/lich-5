# frozen_string_literal: true

require "openssl"
require "socket"
require_relative "launch_result"

module Lich
  module Common
    module Authentication
      # Core EAccess protocol implementation for Simutronics game servers
      # Handles SSL socket creation, certificate management, and game authentication protocol
      module EAccess
        # Authentication error raised when EAccess authentication fails
        class AuthenticationError < StandardError
          attr_reader :error_code

          def initialize(error_code)
            @error_code = error_code
            super("Error(#{error_code})")
          end
        end

        # The result of the legacy enumeration ({.auth} with legacy: true): the
        # character hashes, as an Array, plus the game codes of the instances whose
        # character list was read in full. An instance with no characters adds no
        # entries, so only this list tells "listed, no characters" apart from "not
        # listed" (not subscribed, or not a Stormfront instance).
        class LegacyCharacterList < Array
          # @return [Array<String>] game codes whose C reply was read in full, in server order
          attr_reader :enumerated_game_codes

          # @return [Array<String>] game codes whose C reply had a header but a different
          #   number of characters than the header's count, in server order
          attr_reader :incomplete_game_codes

          # @param enumerated_game_codes [Array<String>] game codes already read in full
          # @param incomplete_game_codes [Array<String>] game codes already read in part
          def initialize(enumerated_game_codes = [], incomplete_game_codes = [])
            super()
            @enumerated_game_codes = enumerated_game_codes
            @incomplete_game_codes = incomplete_game_codes
          end
        end

        PACKET_SIZE = 8192

        # The certificate eaccess.play.net:7910 presents, and the only one Lich
        # trusts there by default. It is self-signed, so no CA can vouch for it:
        # it has to be known in advance, not learned from the first connection.
        # Valid 2018-07-16 to 3017-11-16. SHA-256 fingerprint:
        # 10:B7:37:E6:61:98:7D:15:BC:5C:82:45:E3:F8:B7:82:91:D4:1E:D8:AB:C7:66:72:EC:B0:2F:E7:8E:D0:21:8A
        CERTIFICATE_PEM = <<~PEM
          -----BEGIN CERTIFICATE-----
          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
          AfksN019Wv0yPmHgubaJB2AT4ic=
          -----END CERTIFICATE-----
        PEM

        # A certificate the user chose to trust as well as {CERTIFICATE_PEM}, as a
        # PEM file in DATA_DIR. Lich never creates it. It exists so that a
        # certificate change at Simutronics can be accepted before a Lich update
        # ships the new one.
        OVERRIDE_PEM_NAME = "simu_override.pem"

        # Raised when the server's certificate is rejected. An SSLError, so that
        # Authenticator treats it as an unreachable endpoint and hands a normal
        # login to WebLogin, which is verified against the public CAs.
        class CertificateError < OpenSSL::SSL::SSLError; end

        # Character code that enters the character generator instead of selecting an existing character.
        # When sent via the L command, the game server starts the character creation flow.
        NEW_CHARACTER_CODE = "0"

        # The header of a C (character list) reply: "C" and four counts. The
        # code/name pairs follow it, each field after a tab. When the instance has
        # no characters the reply ends right after the last count, with no
        # trailing tab or newline (e.g. "C\t0\t1\t0\t1"), so the terminator is
        # optional.
        C_RESPONSE_HEADER = /^C(?:\t[0-9]+){4}(?:[\t\n]|$)/

        # A C reply that ends partway through its header: "C" and fewer than four
        # counts, or a last count cut short. It holds no characters, but without
        # its full header {C_RESPONSE_HEADER} can't strip the counts, so they
        # would be read as code/name pairs.
        C_RESPONSE_TRUNCATED_HEADER = /\AC(?:\t[0-9]*){0,4}\z/

        # Bounds the TCP connect to eaccess.play.net:7910 so a silently-dropped
        # SYN (firewalled/blocked, no RST) fails in seconds instead of hanging
        # on the OS connect timeout (commonly ~75s on Linux, driven by
        # tcp_syn_retries) -- observed live when the port is unreachable but
        # not actively refused. This only bounds the TCP handshake itself; it
        # is not a substitute for auth_with_timeout's overall watchdog, which
        # also covers the TLS handshake and the K/A/M/F/G/P/C/L exchange.
        CONNECT_TIMEOUT = 5

        # Simutronics-recognized rejection tokens the `A` command can return.
        # Distinguishes a normal, expected credential rejection from an
        # unrecognized/empty/malformed response, which points at a different
        # class of problem (relay or backend divergence) -- see
        # https://github.com/elanthia-online/lich-5/wiki/EAccess-Failure-Diagnostics.
        KNOWN_REJECTION_TOKENS = %w[REJECT NORECORD INVALID PASSWORD].freeze

        # @param error [StandardError] the error raised by the a_response stage
        # @return [String] a probable-cause hint distinguishing a normal credential
        #   rejection from an unrecognized response
        # @api private
        def self.classify_a_response_failure(error)
          code = error.respond_to?(:error_code) ? error.error_code : nil
          if code && KNOWN_REJECTION_TOKENS.any? { |token| code.include?(token) }
            "recognized credential rejection (#{code}) -- normal, not a backend issue"
          else
            "unrecognized/malformed response -- possible application/backend divergence"
          end
        end

        # Wraps a step of the connect/handshake/protocol exchange so a
        # failure is logged with which stage it happened in, how long that
        # stage ran before failing, and a probable-cause hint -- see
        # https://github.com/elanthia-online/lich-5/wiki/EAccess-Failure-Diagnostics for the full taxonomy. Never
        # logs raw protocol response bodies, the account password, or the
        # session key: only the stage name, exception class/message, and the
        # derived probable-cause classification.
        #
        # Also records the stage name on the current thread so
        # auth_with_timeout can report which stage was in flight if the
        # overall watchdog has to kill a hung attempt.
        #
        # @param name [String] stage identifier (see https://github.com/elanthia-online/lich-5/wiki/EAccess-Failure-Diagnostics)
        # @param probable_cause [String, Proc] a fixed hint, or a callable receiving the raised
        #   error and returning a hint -- used when the classification depends on what failed
        #   (e.g. a_response's recognized-rejection-vs-divergence split)
        # @yield the stage's work
        # @return the block's return value
        # @raise [StandardError] re-raises whatever the block raised, after logging
        # @api private
        def self.stage(name, probable_cause:)
          Thread.current[:eaccess_stage] = name
          started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          yield
        rescue StandardError => e
          duration = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at).round(3)
          cause = probable_cause.respond_to?(:call) ? probable_cause.call(e) : probable_cause
          Lich.log "warn: EAccess stage '#{name}' failed after #{duration}s (#{e.class}: #{e.message}) -- likely cause: #{cause}"
          raise
        end

        # @return [String] where Lich writes its copy of {CERTIFICATE_PEM}
        # @api private
        def self.pem
          @pem ||= File.join(DATA_DIR, "simu.pem")
        end

        # @return [String] path of the optional user-supplied certificate, see {OVERRIDE_PEM_NAME}
        # @api private
        def self.override_pem
          File.join(DATA_DIR, OVERRIDE_PEM_NAME)
        end

        # Writes {CERTIFICATE_PEM} to {.pem} unless it is already there. The file is
        # never read back as a trust anchor. It is kept right for older Lich
        # versions sharing DATA_DIR, which do trust it: this also replaces a wrong
        # certificate one of them saved. A failed write is logged and ignored, as
        # this login does not need the file.
        #
        # @return [void]
        # @api private
        def self.write_pem
          if File.exist?(pem)
            current = File.read(pem)
            return if current == CERTIFICATE_PEM

            Lich.log "warn: EAccess replacing #{pem}: it did not hold the expected certificate (had #{describe_pem(current)})"
          end
          File.write(pem, CERTIFICATE_PEM)
        rescue SystemCallError, IOError => e
          Lich.log "warn: EAccess could not write #{pem} (#{e.class}: #{e.message}); continuing without it"
        end

        # @return [Array<OpenSSL::X509::Certificate>] the built-in certificate, then the user's
        #   override if there is a readable one
        # @api private
        def self.trusted_certificates
          certificates = [OpenSSL::X509::Certificate.new(CERTIFICATE_PEM)]
          return certificates unless File.exist?(override_pem)

          begin
            override = OpenSSL::X509::Certificate.new(File.read(override_pem))
            Lich.log "warn: EAccess also trusting the certificate in #{override_pem} (#{fingerprint(override)})"
            certificates << override
          rescue OpenSSL::X509::CertificateError, SystemCallError, IOError => e
            Lich.log "warn: EAccess ignoring #{override_pem} (#{e.class}: #{e.message})"
          end
          certificates.uniq(&:to_der)
        end

        # @param certificate [OpenSSL::X509::Certificate]
        # @return [String] SHA-256 fingerprint, in the format `openssl x509 -fingerprint -sha256` prints
        # @api private
        def self.fingerprint(certificate)
          "SHA256 #{OpenSSL::Digest::SHA256.hexdigest(certificate.to_der).upcase.scan(/../).join(':')}"
        end

        # @param text [String] contents of a PEM file, possibly not a certificate
        # @return [String] its fingerprint, or a note that it isn't a certificate
        # @api private
        def self.describe_pem(text)
          fingerprint(OpenSSL::X509::Certificate.new(text))
        rescue OpenSSL::X509::CertificateError
          "no readable certificate"
        end

        # Opens a TLS connection to the EAccess server, verified against
        # {.trusted_certificates}. The server must present one of those exact
        # certificates: the built-in one is a CA certificate, so chain validation
        # alone would also accept anything signed with its key.
        #
        # @param hostname [String] server to connect to
        # @param port [Integer] server port
        # @return [OpenSSL::SSL::SSLSocket] the connected, verified socket
        # @raise [CertificateError] when the server's certificate is rejected
        # @api private
        def self.socket(hostname = "eaccess.play.net", port = 7910)
          write_pem
          trusted = trusted_certificates
          # Bounded connect -- see CONNECT_TIMEOUT.
          socket = stage("tcp_connect:main", probable_cause: "firewall/routing/load-balancer silently dropping packets (probable), or the host actively refusing (distinct cause)") do
            Socket.tcp(hostname, port, connect_timeout: CONNECT_TIMEOUT)
          end
          presented = nil
          cert_store = OpenSSL::X509::Store.new
          # Lets an override that isn't self-signed be a trust anchor.
          cert_store.flags = OpenSSL::X509::V_FLAG_PARTIAL_CHAIN
          trusted.each { |certificate| cert_store.add_cert(certificate) }
          ssl_context = OpenSSL::SSL::SSLContext.new
          ssl_context.cert_store = cert_store
          ssl_context.verify_mode = OpenSSL::SSL::VERIFY_PEER
          ssl_context.verify_callback = lambda do |preverify_ok, store_context|
            # Recorded at any depth: a chain with an untrusted CA fails before depth 0.
            presented ||= store_context.chain&.first
            next preverify_ok unless store_context.error_depth.zero?

            preverify_ok && trusted.any? { |certificate| certificate.to_der == store_context.current_cert.to_der }
          end
          ssl_socket = OpenSSL::SSL::SSLSocket.new(socket, ssl_context)
          ssl_socket.sync_close = true
          stage("tls_handshake:main", probable_cause: method(:classify_handshake_failure)) do
            ssl_socket.connect
          rescue StandardError => e
            # sync_close only closes the underlying TCP socket when the
            # SSLSocket itself is explicitly closed -- a failed connect never
            # reaches that point, and would otherwise leak this descriptor
            # across retries/fallback.
            socket.close rescue nil
            raise unless e.is_a?(OpenSSL::SSL::SSLError) && e.message.include?("certificate verify failed")

            raise CertificateError, "#{hostname}:#{port} did not present a trusted certificate (#{e.message}). " \
                                    "Presented: #{presented ? fingerprint(presented) : 'unknown'}. " \
                                    "Trusted: #{trusted.map { |certificate| fingerprint(certificate) }.join(', ')}"
          end
          ssl_socket
        end

        # @param error [StandardError] the error raised by the tls_handshake:main stage
        # @return [String] a probable-cause hint
        # @api private
        def self.classify_handshake_failure(error)
          return "TLS termination misconfiguration (not probable on its own)" unless error.is_a?(CertificateError)

          "Simutronics changed its certificate, something is intercepting the connection, or this computer's clock is wrong. " \
            "No password was sent on this connection. Update Lich; only if Simutronics is confirmed to have changed the certificate, " \
            "save the new one as #{override_pem}"
        end

        # Authenticates with the EAccess server and launches a character session.
        #
        # When +generator+ is true, the character lookup is skipped and the server
        # enters the character generator (character code "0") instead of selecting
        # an existing character.
        #
        # @param password [String] account password (plaintext, will be hashed)
        # @param account [String] account name
        # @param character [String, nil] character name to select
        # @param game_code [String, nil] game instance code (e.g. "DR", "GS3")
        # @param legacy [Boolean] use legacy multi-game enumeration flow
        # @param generator [Boolean] enter the character generator instead of selecting a character
        # @return [Hash, LegacyCharacterList] login info hash (normal) or list of character hashes (legacy)
        # @raise [AuthenticationError] on auth failure or character not found
        def self.auth(password:, account:, character: nil, game_code: nil, legacy: false, generator: false)
          # Set Account module state
          if defined?(Lich::Common::Account)
            Lich::Common::Account.name = account
            Lich::Common::Account.game_code = game_code
            Lich::Common::Account.character = character
          end

          conn = EAccess.socket()
          begin
            hashkey = stage("k_response", probable_cause: "a relay or the EAccess target behind 7910 (possible)") do
              conn.puts "K\n"
              key = EAccess.read(conn)
              # A malformed/empty K response would otherwise silently produce
              # garbage password bytes below, surfacing two steps later as an
              # unrelated-looking a_response failure instead of being
              # attributed to this stage.
              raise AuthenticationError, "MALFORMED_K_RESPONSE" if key.to_s.strip.empty?

              key
            end
            # pp "hash=%s" % hashkey
            password = password.split('').map { |c| c.getbyte(0) }
            hashkey = hashkey.split('').map { |c| c.getbyte(0) }
            password.each_index { |i| password[i] = ((password[i] - 32) ^ hashkey[i]) + 32 }
            password = password.map { |c| c.chr }.join

            stage("a_response", probable_cause: ->(e) { classify_a_response_failure(e) }) do
              conn.puts "A\t#{account}\t#{password}\n"
              response = EAccess.read(conn)
              unless /KEY\t(?<key>.*)\t/.match(response)
                error_code = response.split(/\s+/).last
                raise AuthenticationError, error_code
              end
            end
            # pp "A:response=%s" % response
            response = stage("m_response", probable_cause: "session accepted but the immediate follow-up command failed -- possible session-affinity issue on a load-balanced backend") do
              conn.puts "M\n"
              m_response = EAccess.read(conn)
              raise StandardError, m_response unless m_response =~ /^M\t/

              m_response
            end
            # pp "M:response=%s" % response

            unless legacy
              stage("entitlement_response", probable_cause: "a backend/DB dependency specific to entitlements, not the auth path itself") do
                conn.puts "F\t#{game_code}\n"
                response = EAccess.read(conn)
                # F reports the account's tier for this instance. NEW_TO_GAME is the
                # normal response for any instance the account is not subscribed to --
                # not an error. The generator path tolerates it because character
                # creation is exactly the flow that targets instances the account does
                # not already hold; whether creation is permitted is decided later by
                # the L response, not here.
                unless response =~ /NORMAL|PREMIUM|TRIAL|INTERNAL|FREE/ || (generator && response =~ /NEW_TO_GAME/)
                  raise StandardError, response
                end
                if defined?(Lich::Common::Account)
                  Lich::Common::Account.subscription = response
                end
                # pp "F:response=%s" % response
                conn.puts "G\t#{game_code}\n"
                EAccess.read(conn)
                # pp "G:response=%s" % response
                conn.puts "P\t#{game_code}\n"
                EAccess.read(conn)
                # pp "P:response=%s" % response
                conn.puts "C\n"
                response = EAccess.read(conn)
                # pp "C:response=%s" % response
                if defined?(Lich::Common::Account)
                  Lich::Common::Account.members = response
                end
              end

              char_code = generator ? NEW_CHARACTER_CODE : resolve_char_code(response, character)

              login_info = stage("l_response", probable_cause: "protocol/backend divergence at the final step") do
                conn.puts "L\t#{char_code}\tSTORM\n"
                l_response = EAccess.read(conn)
                # Both success and failure are prefixed with "L\t" (e.g. the server
                # returns "L\tPROBLEM\t1" when the account is not entitled to create on
                # this instance), so require the explicit OK before parsing the launch
                # payload -- otherwise a PROBLEM line is parsed into a garbage hash.
                unless l_response =~ /^L\tOK\t/
                  # On the generator path a PROBLEM here means the account has no
                  # entitlement to create a character on this instance (e.g. an
                  # unsubscribed Fallen/Shattered). Fail fast with a clear code rather
                  # than crash or launch broken data.
                  raise AuthenticationError, "GENERATOR_NOT_AVAILABLE" if generator
                  raise StandardError, l_response
                end
                # pp "L:response=%s" % l_response
                parsed = l_response.sub(/^L\tOK\t/, '')
                                   .split("\t")
                                   .map { |kv|
                                     k, v = kv.split("=")
                                     [k.downcase, v]
                                   }.to_h
                LaunchResult.normalize(parsed)
              end
            else
              login_info = LegacyCharacterList.new
              for game in response.sub(/^M\t/, '').scan(/[^\t]+\t[^\t\n]+/)
                game_code, game_name = game.split("\t")
                # pp "M:response = %s" % response
                conn.puts "N\t#{game_code}\n"
                response = EAccess.read(conn)
                if response =~ /STORM/
                  conn.puts "F\t#{game_code}\n"
                  response = EAccess.read(conn)
                  if response =~ /NORMAL|PREMIUM|TRIAL|INTERNAL|FREE/
                    if defined?(Lich::Common::Account)
                      Lich::Common::Account.subscription = response
                    end
                    conn.puts "G\t#{game_code}\n"
                    EAccess.read(conn)
                    conn.puts "P\t#{game_code}\n"
                    EAccess.read(conn)
                    conn.puts "C\n"
                    response = EAccess.read(conn)
                    if defined?(Lich::Common::Account)
                      Lich::Common::Account.members = response
                    end
                    # Only a reply read in full counts as listed: --prune drops stored
                    # characters an enumerated instance no longer lists, so a reply cut
                    # short must not count, or the characters it lost would be removed.
                    entries = parse_character_entries(response)
                    case character_count_matches?(response, entries)
                    when true then login_info.enumerated_game_codes << game_code
                    when false then login_info.incomplete_game_codes << game_code
                    end
                    entries.each do |char_code, char_name|
                      hash = { :game_code => "#{game_code}", :game_name => "#{game_name}",
                              :char_code => "#{char_code}", :char_name => "#{char_name}" }
                      login_info.push(hash)
                    end
                  end
                end
              end
            end
            return login_info
          ensure
            conn&.close unless conn&.closed?
          end
        end

        # Resolves the character code for the requested character from the C response.
        #
        # @param c_response [String] raw C command response from the server
        # @param character [String] character name to look up
        # @return [String] character code for the L command
        # @raise [AuthenticationError] when the character is not found in the response
        # @api private
        def self.resolve_char_code(c_response, character)
          char_entry = parse_character_entries(c_response).find { |_code, name| name == character }

          raise AuthenticationError, "CHARACTER_NOT_FOUND" unless char_entry

          char_entry[0]
        end

        # Splits a C reply into its character code/name pairs. The header is
        # removed first, so an instance with no characters gives an empty list
        # rather than pairs made from the header's counts. A reply cut off inside
        # its header gives an empty list for the same reason.
        #
        # @param c_response [String] raw C command response from the server
        # @return [Array<Array(String, String)>] [char_code, char_name] pairs, in server order
        # @api private
        def self.parse_character_entries(c_response)
          return [] if c_response.match?(C_RESPONSE_TRUNCATED_HEADER)

          c_response.sub(C_RESPONSE_HEADER, '')
                    .scan(/[^\t]+\t[^\t\n]+/)
                    .map { |code_name| code_name.split("\t") }
        end

        # Whether a C reply holds as many code/name pairs as its header says. The
        # header's first count is read as the number of characters: the live
        # replies on #2556 have 0 with no pairs and 1 with one pair. {.read} takes
        # a single sysread, so a reply split across reads would still match the
        # header but lack its last pairs.
        #
        # @param c_response [String] raw C command response from the server
        # @param entries [Array<Array(String, String)>] the reply's pairs, from {.parse_character_entries}
        # @return [Boolean, nil] false when the reply ends inside its header; nil
        #   when the reply has no C header at all
        # @api private
        def self.character_count_matches?(c_response, entries)
          header = c_response[C_RESPONSE_HEADER]
          return false if header.nil? && c_response.match?(C_RESPONSE_TRUNCATED_HEADER)
          return nil unless header

          header.split("\t")[1].to_i == entries.size
        end

        # @api private
        def self.read(conn)
          conn.sysread(PACKET_SIZE)
        end

        # Bounds how long the full SGE authentication exchange may block.
        #
        # {.auth} has no connect or read timeouts of its own -- every step (TCP
        # connect, TLS handshake, and each K/A/M/F/G/P/C/L round-trip) is a bare
        # blocking call. An unresponsive SGE backend (e.g. a stalled connect that
        # never gets a SYN-ACK) hangs the caller indefinitely with no exception
        # and no log output. This wraps the whole exchange the same way
        # {Lich::GameBase::Game.open_with_timeout} bounds the game connect.
        #
        # @param timeout [Integer, Float] seconds to wait for the full exchange
        # @param kwargs [Hash] forwarded to {.auth}
        # @return [Hash, Array] see {.auth}
        # @raise [RuntimeError] if the exchange does not complete within +timeout+
        # @raise [StandardError] re-raises whatever {.auth} raises
        # @see .auth
        def self.auth_with_timeout(timeout: 30, **kwargs)
          auth_thread = Thread.new {
            # report_on_exception off: a failed auth is surfaced by the join below
            # (which re-raises it), not by an auto-printed thread warning.
            Thread.current.report_on_exception = false
            auth(**kwargs)
          }
          if auth_thread.join(timeout).nil?
            # The stage marker set by `stage` lives on the thread object
            # itself, readable from here even after kill -- the one case
            # where the exchange hangs with no exception at all (a stalled
            # connect or a read that never returns) otherwise leaves zero
            # indication of which step it was stuck in. See
            # https://github.com/elanthia-online/lich-5/wiki/EAccess-Failure-Diagnostics.
            stalled_stage = auth_thread[:eaccess_stage] || "connect (pre-stage)"
            auth_thread.kill rescue nil
            Lich.log "warn: EAccess timed out after #{timeout}s while in stage '#{stalled_stage}'"
            raise "error: timed out authenticating with EAccess after #{timeout}s"
          end
          auth_thread.value
        end
      end
    end
  end
end
