# frozen_string_literal: true

require_relative 'host_thread'

require 'digest/sha1'
require 'monitor'
require 'securerandom'
require 'socket'
require 'uri'
require 'cgi/escape'
require_relative 'file_service'
require_relative 'protocol'
require_relative 'websocket'
require_relative 'server/connection'

module Lich
  module WebUI
    # Authenticated loopback-only HTTP/WebSocket service for native WebUI pages.
    class Server
      COOKIE_NAME = 'lich_webui'
      MAX_HEADER_BYTES = 8192
      MAX_CLIENTS = 64
      # Sockets still sending request headers. When full, the oldest is
      # dropped for a newcomer, so stalled headers cannot hold the slots a
      # prompt token redemption or page request needs.
      MAX_PENDING_CLIENTS = 16
      READ_TIMEOUT = 5
      WS_POLL_INTERVAL = 0.25
      # A started WebSocket message (header, extended length, mask and every
      # payload fragment) must finish within this many seconds.
      WS_MESSAGE_TIMEOUT = 10
      # Idle WebSockets are pinged; browsers answer pings even for hidden tabs.
      # Silence past WS_IDLE_TIMEOUT retires the socket and its client slot.
      WS_PING_INTERVAL = 20
      WS_IDLE_TIMEOUT = 60
      LAUNCH_TOKEN_LIFETIME = 60
      # Outstanding launch tokens; issuing past the cap retires the oldest.
      MAX_LAUNCH_TOKENS = 64
      # Malformed-request refusals log at most once per interval; the next
      # report carries the count suppressed since the previous one. Authenticated
      # message and WebSocket refusals and handler failures are throttled the
      # same way, each kind (each class and raise location for handler
      # failures) on its own interval.
      REFUSAL_LOG_INTERVAL = 60
      # Every HTTP response (head, body and a streamed image) must be written
      # within this many seconds, as each WebSocket message is, so a peer that
      # stops reading releases its worker and client slot.
      RESPONSE_WRITE_TIMEOUT = Connection::WRITE_TIMEOUT
      # Streamed image bytes are read and written in chunks of at most this size.
      RESPONSE_CHUNK_BYTES = 65_536
      CSP = "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data:; " \
            "connect-src 'self'; frame-src 'none'; object-src 'none'; base-uri 'none'; " \
            "form-action 'self'; frame-ancestors 'none'"
      # A browser must not answer a navigation to a served file from the entry
      # it cached for an image request, or the navigation refusal never runs.
      # Not Sec-Fetch-Mode: an image and a CSS mask of the same file differ
      # there, so each would replace the other's entry on every redraw.
      FILE_VARY = 'Vary: Sec-Fetch-Dest'
      ASSET_ROUTES = {
        '/'                            => ['index.html', 'text/html; charset=utf-8'],
        '/assets/renderers_menus.js'   => ['renderers_menus.js', 'text/javascript; charset=utf-8'],
        '/assets/renderers_layout.js'  => ['renderers_layout.js', 'text/javascript; charset=utf-8'],
        '/assets/renderers_display.js' => ['renderers_display.js', 'text/javascript; charset=utf-8'],
        '/assets/renderers_inputs.js'  => ['renderers_inputs.js', 'text/javascript; charset=utf-8'],
        '/assets/renderers_table.js'   => ['renderers_table.js', 'text/javascript; charset=utf-8'],
        '/assets/renderers_story.js'   => ['renderers_story.js', 'text/javascript; charset=utf-8'],
        '/assets/app.js'               => ['app.js', 'text/javascript; charset=utf-8'],
        '/assets/app.css'              => ['app.css', 'text/css; charset=utf-8'],
      }.freeze
      LOOPBACK_HOSTS = %w[127.0.0.1 ::1].freeze

      attr_reader :host, :port

      # Builds an inactive, bounded loopback listener with fresh authentication.
      # @param assets_dir [String] existing directory containing renderer assets
      # @param pages_provider [#call] returns currently registered page descriptors
      # @param message_handler [#call] handles a connection and decoded message
      # @param disconnect_handler [#call, nil] releases disconnected viewer state
      # @param file_service [FileService, nil] authenticated image route resolver
      # @param host [String] permitted loopback bind address
      # @param port [Integer] listener port, or zero for an ephemeral port
      # @param logger [#call, nil] receives a level and sanitized diagnostic
      # @param server_factory [#call, nil] listener factory accepting host and port
      # @param thread_factory [#call, nil] creates host-owned accept/client workers
      def initialize(assets_dir:, pages_provider:, message_handler:, disconnect_handler: nil, file_service: nil,
                     host: '127.0.0.1', port: 0, logger: nil,
                     server_factory: nil, thread_factory: nil)
        raise ArgumentError, "WebUI host must be loopback, got #{host.inspect}" unless LOOPBACK_HOSTS.include?(host)
        raise ArgumentError, 'port must be an Integer from 0 through 65535' unless port.is_a?(Integer) && port.between?(0, 65_535)
        raise ArgumentError, 'pages_provider must respond to call' unless pages_provider.respond_to?(:call)
        raise ArgumentError, 'message_handler must respond to call' unless message_handler.respond_to?(:call)
        if disconnect_handler && !disconnect_handler.respond_to?(:call)
          raise ArgumentError, 'disconnect_handler must respond to call'
        end
        raise ArgumentError, 'assets_dir must be a directory' unless File.directory?(assets_dir)

        @host = host
        @port = port
        @assets_dir = File.realpath(assets_dir)
        @pages_provider = pages_provider
        @message_handler = message_handler
        @disconnect_handler = disconnect_handler
        @file_service = file_service
        @logger = logger || proc { |_level, _message| }
        @server_factory = server_factory || ->(bind_host, bind_port) { TCPServer.new(bind_host, bind_port) }
        @thread_factory = thread_factory || HostThread.method(:start)
        @session_token = SecureRandom.hex(32)
        @launch_tokens = {}
        @refusal_logged_at = nil
        @refusals_suppressed = 0
        # Authenticated refusal kind => [logged_at, suppressed since then].
        @refusal_windows = {}
        @server = nil
        @accept_thread = nil
        @client_threads = []
        @client_sockets = []
        @pending_sockets = []
        @connections = []
        @mutex = Mutex.new
        # Orders hello against broadcasts; reentrant in case pages_provider publishes.
        @publish_monitor = Monitor.new
        @stopping = false
      end

      # Names this listener by class, bind address and liveness only. The session
      # credential, launch credentials, connections and sockets never appear.
      # Liveness is read without the server mutex so inspection cannot block or
      # re-enter it. Ruby's pp prints through it too.
      # @return [String] bounded inspection text
      def inspect
        "#<#{self.class.name} host=#{host.inspect} port=#{port.inspect} running=#{running_locked?}>"
      end

      # Serializes as the same opaque summary as inspect, so YAML never walks
      # the host objects behind it.
      # @param coder [Psych::Coder] coder receiving the scalar
      # @return [void]
      def encode_with(coder)
        coder.scalar = inspect
      end

      # Starts or repairs the accept worker while retaining a usable loopback listener.
      # Startup failures stop owned resources before propagating the error.
      # @return [Server] self
      # @raise [Error] if the bound listener is not loopback
      def start
        @mutex.synchronize do
          return self if running_locked?

          @stopping = false
          # If the accept worker failed, reuse its live listener. Rebinding the
          # still-owned port both fails and needlessly disconnects other pages.
          @server = nil if @server&.closed?
          @server ||= @server_factory.call(host, port)
          bound = @server.addr
          unless loopback_address?(bound[3])
            @server.close
            @server = nil
            raise Error, "WebUI listener resolved outside loopback: #{bound[3]}"
          end
          @port = bound[1]
          @accept_thread = @thread_factory.call { accept_loop }
        end
        self
      rescue StandardError
        stop
        raise
      end

      # Checks whether the accept worker is alive under the server mutex.
      # @return [Boolean]
      def running?
        @mutex.synchronize { running_locked? }
      end

      # Issues a single-use expiring credential for a validated local redirect target.
      # Treat the returned URL as a secret; it establishes the browser session cookie.
      # At most MAX_LAUNCH_TOKENS stay outstanding; the oldest is retired first.
      # @param to [String] local target path; invalid targets fall back to /
      # @return [String] authentication URL
      # @raise [Error] if the server is not running
      def launch_url(to: '/')
        raise Error, 'WebUI server is not running' unless running?
        target = valid_redirect_target?(to) ? to : '/'
        token = SecureRandom.hex(32)
        @mutex.synchronize do
          expire_launch_tokens!
          @launch_tokens.shift while @launch_tokens.size >= MAX_LAUNCH_TOKENS
          @launch_tokens[token] = monotonic_time + LAUNCH_TOKEN_LIFETIME
        end
        "http://#{url_host}:#{port}/auth?token=#{token}&to=#{URI.encode_www_form_component(target)}"
      end

      # Queues a JSON message on a snapshot of authenticated connections.
      # Each connection writes on its own worker, so a slow viewer delays only itself.
      # Serialized with connection bootstrap so a new viewer receives hello first.
      # @param payload [String, Object] already encoded JSON or a JSON-serializable value
      # @return [void]
      # @raise [Protocol::Refusal] when the message exceeds Protocol::MAX_RENDER_BYTES
      def broadcast(payload)
        json = payload.is_a?(String) ? payload : JSON.generate(payload)
        @publish_monitor.synchronize do
          connections = @mutex.synchronize { @connections.dup }
          connections.each { |connection| connection.send_text(json) }
        end
      end

      # Closes admitted HTTP and WebSocket sockets before joining their workers.
      # @return [nil] after listener and client shutdown
      def stop
        server = nil
        accept_thread = nil
        clients = nil
        connections = nil
        sockets = nil
        @mutex.synchronize do
          @stopping = true
          server = @server
          accept_thread = @accept_thread
          clients = @client_threads.dup
          connections = @connections.dup
          sockets = @client_sockets.dup
          @server = nil
          @accept_thread = nil
          @client_threads.clear
          @connections.clear
          @client_sockets.clear
          @pending_sockets.clear
          @launch_tokens.clear
        end
        connections.each(&:close)
        sockets.each do |socket|
          socket.close unless socket.closed?
        rescue IOError, SystemCallError
          nil # The worker may have closed it concurrently.
        end
        server&.close
        join_or_kill(accept_thread)
        clients.each { |thread| join_or_kill(thread) }
        nil
      rescue IOError, SystemCallError
        nil
      end

      private

      # Reserves a bounded socket slot before starting each request worker.
      # Excess clients are closed immediately without allocating another thread.
      # A full header-phase pool evicts its oldest socket for the newcomer.
      # @return [void]
      def accept_loop
        loop do
          listener = @mutex.synchronize { @server }
          break unless listener

          socket = nil
          socket = listener.accept
          evicted = nil
          admitted = @mutex.synchronize do
            next false if @stopping

            if @pending_sockets.size >= MAX_PENDING_CLIENTS
              evicted = @pending_sockets.shift
              @client_sockets.delete(evicted)
            end
            next false unless @client_sockets.size < MAX_CLIENTS

            @client_sockets << socket
            @pending_sockets << socket
          end
          release_pending(evicted) if evicted
          unless admitted
            socket.close
            next
          end
          thread = @thread_factory.call(socket) { |client| handle_client_thread(client) }
          @mutex.synchronize do
            @client_threads.reject! { |client| !client.alive? }
            @client_threads << thread if thread.alive?
          end
        rescue IOError, Errno::EBADF
          @mutex.synchronize { @client_sockets.delete(socket) }
          socket&.close unless socket&.closed?
          break if stopping?
          raise
        rescue StandardError => error
          socket&.close
          @mutex.synchronize { @client_sockets.delete(socket) }
          log(:warning, "WebUI accept refusal=#{error.class}")
        end
      end

      # Releases admission even when parsing, dispatch or the worker raises.
      # @param socket [Socket] admitted client, including upgraded WebSockets
      # @return [void]
      def handle_client_thread(socket)
        handle_client(socket)
      ensure
        @mutex.synchronize do
          @client_sockets.delete(socket)
          @pending_sockets.delete(socket)
          @client_threads.delete(Thread.current)
        end
      end

      # Ends an evicted header-phase socket; its worker sees EOF and releases it.
      # Shutdown, not close, so the worker's own select and read return at once.
      # @return [void]
      def release_pending(socket)
        socket.shutdown(Socket::SHUT_RDWR)
      rescue IOError, SystemCallError
        nil
      end

      # Dispatches one HTTP request; upgraded sockets remain with their worker.
      # @param socket [Socket] admitted client connection
      # @return [void]
      def handle_client(socket)
        websocket = false
        request = begin
          read_request(socket)
        ensure
          @mutex.synchronize { @pending_sockets.delete(socket) }
        end
        return unless request
        return respond_error(socket, 403, 'Forbidden') unless host_allowed?(request)
        return respond_error(socket, 403, 'Forbidden') unless fetch_metadata_allowed?(request)

        case request[:path]
        when '/auth' then handle_auth(socket, request)
        when '/ws'
          websocket = true
          return handle_websocket(socket, request)
        when *ASSET_ROUTES.keys then handle_asset(socket, request)
        when %r{\A/files/([A-Za-z0-9_-]{1,128})/(.+)\z}
          handle_file(socket, request, Regexp.last_match(1), Regexp.last_match(2))
        else
          respond_error(socket, 404, 'Not Found')
        end
      rescue IOError, SystemCallError
        nil # Disconnect, shutdown or a missed write deadline can interrupt any read or write.
      rescue StandardError => error
        log_request_refusal(error)
        begin
          respond_error(socket, 400, 'Bad Request') unless websocket
        rescue IOError, SystemCallError
          nil # The peer may already have gone; the refusal above is the diagnostic.
        end
      ensure
        begin
          socket.close unless websocket
        rescue IOError, SystemCallError
          nil
        end
      end

      # Reads bounded HTTP headers under a monotonic deadline without accepting a body.
      # @return [Hash, nil] parsed request, or nil on timeout/EOF
      # @raise [Error] for excessive headers
      def read_request(socket)
        deadline = monotonic_time + READ_TIMEOUT
        buffer = +''
        until buffer.include?("\r\n\r\n")
          remaining = deadline - monotonic_time
          return nil unless remaining.positive? && IO.select([socket], nil, nil, remaining)

          chunk = socket.read_nonblock(4096, exception: false)
          return nil if chunk.nil?
          next if chunk == :wait_readable

          buffer << chunk
          raise Error, 'HTTP request headers are too large' if buffer.bytesize > MAX_HEADER_BYTES
        end
        parse_request(buffer)
      end

      # Parses HTTP/1.1 origin-form requests, rejecting duplicate headers, request
      # bodies and Transfer-Encoding framing.
      # @return [Hash] method, path, query, and normalized headers
      # @raise [Error] for malformed or unsupported request framing
      def parse_request(raw)
        head = raw.split("\r\n\r\n", 2).first
        lines = head.split("\r\n")
        method, target, version = lines.shift.to_s.split(' ', 3)
        raise Error, 'malformed request line' unless method && target&.start_with?('/') && version == 'HTTP/1.1'
        raise Error, 'absolute or scheme-relative request target refused' if target.start_with?('//')

        headers = {}
        lines.each do |line|
          name, value = line.split(':', 2)
          raise Error, 'malformed header' unless name && value
          key = name.strip.downcase
          raise Error, "duplicate HTTP header #{key}" if headers.key?(key)
          headers[key] = value.strip
        end
        raise Error, 'Transfer-Encoding is not accepted' if headers.key?('transfer-encoding')

        content_length = Integer(headers.fetch('content-length', '0'), exception: false)
        raise Error, 'invalid Content-Length' unless content_length&.between?(0, Protocol::MAX_MESSAGE_BYTES)
        raise Error, 'request bodies are not accepted' unless content_length.zero?

        path, query = target.split('?', 2)
        { method: method, path: path, query: query, headers: headers }
      end

      # Redeems a short-lived token. File-bootstrap navigation first commits an
      # authenticated document so the next navigation can send a Strict cookie.
      # @param socket [Socket] requesting connection
      # @param request [Hash] parsed HTTP request
      # @return [void]
      def handle_auth(socket, request)
        return respond_error(socket, 405, 'Method Not Allowed') unless request[:method] == 'GET'

        params = URI.decode_www_form(request[:query].to_s).to_h
        token = params['token'].to_s
        accepted = @mutex.synchronize do
          expire_launch_tokens!
          expiry = @launch_tokens.delete(token)
          expiry && expiry >= monotonic_time
        end
        return respond_error(socket, 403, 'Forbidden') unless accepted

        target = valid_redirect_target?(params['to']) ? params['to'] : '/'
        headers = ["Set-Cookie: #{cookie_name}=#{@session_token}; HttpOnly; SameSite=Strict; Path=/"]
        if request[:headers]['sec-fetch-site'] == 'cross-site'
          body = %(<meta http-equiv="refresh" content="0;url=#{CGI.escapeHTML(target)}">)
          respond(socket, 200, 'OK', body, content_type: 'text/html; charset=utf-8', extra_headers: headers)
        else
          respond(socket, 302, 'Found', '', extra_headers: ["Location: #{target}", *headers])
        end
      rescue ArgumentError
        respond_error(socket, 400, 'Bad Request')
      end

      # Serves only allowlisted static assets after authentication and optional-Origin checks.
      # ETags avoid retransmitting unchanged assets; arbitrary filesystem paths are not accepted.
      # @return [void]
      def handle_asset(socket, request)
        return respond_error(socket, 405, 'Method Not Allowed') unless request[:method] == 'GET'
        return respond_error(socket, 403, 'Forbidden') unless authorized?(request)
        return respond_error(socket, 403, 'Forbidden') unless origin_allowed_if_present?(request)

        filename, content_type = ASSET_ROUTES.fetch(request[:path])
        path = File.join(@assets_dir, filename)
        return respond_error(socket, 404, 'Not Found') unless File.file?(path)

        body = File.binread(path)
        etag = %Q("#{Digest::SHA1.hexdigest(body)}")
        if request[:headers]['if-none-match'] == etag
          respond(socket, 304, 'Not Modified', '', extra_headers: ["ETag: #{etag}"])
        else
          respond(socket, 200, 'OK', body, content_type: content_type, extra_headers: ["ETag: #{etag}"])
        end
      end

      # Authenticates an image request before delegating realpath containment to FileService.
      # @return [void]
      def handle_file(socket, request, alias_name, relative_path)
        return respond_error(socket, 405, 'Method Not Allowed') unless request[:method] == 'GET'
        return respond_error(socket, 403, 'Forbidden') unless authorized?(request)
        return respond_error(socket, 403, 'Forbidden') unless origin_allowed_if_present?(request)
        return respond_error(socket, 404, 'Not Found') unless @file_service

        resolved = @file_service.resolve(alias_name, relative_path)
        return respond_error(socket, 404, 'Not Found') unless resolved

        path, content_type, = resolved
        File.open(path, 'rb') do |file|
          size = file.size
          deadline = monotonic_time + RESPONSE_WRITE_TIMEOUT
          respond(socket, 200, 'OK', '', content_type: content_type, cache_control: 'private, max-age=60',
                                         extra_headers: [FILE_VARY], content_length: size, deadline: deadline)
          # Streamed in bounded chunks under the same deadline as its head; the
          # image is never read whole into memory.
          stream_body(socket, file, size, deadline)
        end
      end

      # Copies up to size bytes from file to socket in RESPONSE_CHUNK_BYTES chunks.
      # @param deadline [Float] monotonic time by which the whole response is written
      # @return [void]
      # @raise [Errno::ETIMEDOUT] when the peer stops reading past the deadline
      def stream_body(socket, file, size, deadline)
        remaining = size
        buffer = String.new(capacity: RESPONSE_CHUNK_BYTES)
        while remaining.positive?
          chunk = file.read([remaining, RESPONSE_CHUNK_BYTES].min, buffer)
          break unless chunk

          write_before(socket, chunk, deadline)
          remaining -= chunk.bytesize
        end
      end

      # Requires cookie authentication and an allowed Origin before creating a connection.
      # Disconnect notification and socket/index cleanup run even when dispatch fails.
      # @return [void]
      def handle_websocket(socket, request)
        unless request[:method] == 'GET' && authorized?(request) && origin_allowed?(request)
          return respond_error(socket, 403, 'Forbidden')
        end
        headers = request[:headers]
        unless headers['upgrade'].to_s.casecmp('websocket').zero? &&
               headers['connection'].to_s.downcase.split(/\s*,\s*/).include?('upgrade') &&
               headers['sec-websocket-version'] == '13' && headers['sec-websocket-key']
          return respond_error(socket, 400, 'Bad Request')
        end

        write_before(
          socket,
          "HTTP/1.1 101 Switching Protocols\r\n" \
          "Upgrade: websocket\r\n" \
          "Connection: Upgrade\r\n" \
          "Sec-WebSocket-Accept: #{WebSocket.accept_key(headers['sec-websocket-key'])}\r\n\r\n",
          monotonic_time + RESPONSE_WRITE_TIMEOUT
        )
        connection = Connection.new(socket, logger: @logger)
        # Hello is queued and the connection published under the broadcast
        # lock: a broadcast either precedes this snapshot of pages or reaches
        # the connection after hello, so no update is lost or reordered.
        @publish_monitor.synchronize do
          connection.send_text(Protocol.hello(viewer_id: connection.viewer_id, pages: @pages_provider.call))
          @mutex.synchronize { @connections << connection }
        end
        websocket_loop(connection)
      ensure
        if connection
          begin
            @disconnect_handler&.call(connection)
          rescue StandardError => error
            log(:warning, "WebUI disconnect handler failed=#{error.class}")
          end
          connection.close
          @mutex.synchronize { @connections.delete(connection) }
        end
        begin
          socket.close
        rescue IOError, SystemCallError
          nil
        end
      end

      # Processes bounded text messages and interleaved pings until close, EOF,
      # refusal or silence. Each message read has one deadline, and an idle peer
      # is pinged, then retired if it stays silent past WS_IDLE_TIMEOUT.
      # @return [void]
      def websocket_loop(connection)
        last_seen = monotonic_time
        pinged = false
        while connection.alive?
          unless IO.select([connection.socket], nil, nil, WS_POLL_INTERVAL)
            idle = monotonic_time - last_seen
            if idle >= WS_IDLE_TIMEOUT
              log(:info, 'WebUI websocket retired after idle timeout')
              break
            end
            pinged = connection.send_ping if idle >= WS_PING_INTERVAL && !pinged
            next
          end

          deadline = monotonic_time + WS_MESSAGE_TIMEOUT
          frame = WebSocket.read_message(connection.socket, deadline: deadline) do |control|
            connection.send_pong(control.payload) if control.ping?
          end
          break unless frame

          last_seen = monotonic_time
          pinged = false
          break if frame.close?
          dispatch_message(connection, frame.payload) if frame.text?
        end
      rescue WebSocket::ProtocolError => error
        log_throttled_refusal(:websocket, "WebUI websocket refusal=#{error.class}")
      end

      # Validates wire input and returns generic refusals without echoing raw payloads/errors.
      # @return [void]
      def dispatch_message(connection, raw)
        message = Protocol.parse_client_message(raw)
        @message_handler.call(connection, message)
      rescue Protocol::Refusal => error
        log_throttled_refusal(:message, "WebUI message refusal=#{error.reason}")
        connection.send_text(Protocol.refusal(reason: error.reason, message: 'Message refused'))
      rescue StandardError => error
        location = error_location(error)
        log_throttled_refusal([:handler, error.class, location], "WebUI handler refusal=#{error.class} at=#{location}")
        connection.send_text(Protocol.refusal(reason: :handler, message: 'Message refused'))
      end

      # Names where an error was raised (file basename, line and method) so
      # unrelated failures are distinguishable without logging its message,
      # which may carry payloads or credentials.
      # @param error [Exception] handler failure
      # @return [String] sanitized raise location, or "unknown"
      def error_location(error)
        location = error.backtrace_locations&.first
        return 'unknown' unless location

        "#{File.basename(location.path.to_s)}:#{location.lineno}:#{location.label}"
      end

      # Logs the first malformed-request refusal of each REFUSAL_LOG_INTERVAL
      # and counts the rest, so a local client cannot flood diagnostics.
      # Only the error class is logged, never request contents.
      # @param error [StandardError] refusal cause
      # @return [void]
      def log_request_refusal(error)
        suppressed = @mutex.synchronize do
          @refusal_logged_at, @refusals_suppressed, report = refusal_window(@refusal_logged_at, @refusals_suppressed)
          report
        end
        log_refusal("WebUI request refused=#{error.class}", suppressed)
      end

      # Applies the REFUSAL_LOG_INTERVAL throttle to one authenticated refusal
      # kind, so a connected client cannot flood diagnostics with refusals.
      # The message names only a class, refusal reason or raise location, never
      # the payload.
      # @param kind [Symbol, Array] refusal kind with its own interval
      # @param message [String] sanitized diagnostic for this refusal
      # @return [void]
      def log_throttled_refusal(kind, message)
        suppressed = @mutex.synchronize do
          logged_at, count, report = refusal_window(*@refusal_windows.fetch(kind, [nil, 0]))
          @refusal_windows[kind] = [logged_at, count]
          report
        end
        log_refusal(message, suppressed)
      end

      # Advances one refusal kind's interval; the caller holds @mutex.
      # @param logged_at [Float, nil] monotonic time of the kind's last report
      # @param suppressed [Integer] refusals counted since that report
      # @return [Array] new logged_at, new suppressed count, and the suppressed
      #   count to report now, or nil when this refusal is suppressed
      def refusal_window(logged_at, suppressed)
        Diagnostics.log_window(logged_at, suppressed, now: monotonic_time, interval: REFUSAL_LOG_INTERVAL)
      end

      # Logs an admitted refusal with the count suppressed before it.
      # @param message [String] sanitized diagnostic
      # @param suppressed [Integer, nil] count to append, or nil to log nothing
      # @return [void]
      def log_refusal(message, suppressed)
        return unless suppressed

        message += " suppressed=#{suppressed}" if suppressed.positive?
        log(:warning, message)
      end

      # Compares the request cookie with this service's session credential.
      # This is service-wide authentication, not owner-specific authorization.
      # @return [Boolean]
      def authorized?(request)
        Protocol.secure_compare(@session_token, cookie_token(request))
      end

      # Extracts this port-named session cookie without treating other cookies as credentials.
      # @return [String, nil] supplied token
      def cookie_token(request)
        request[:headers]['cookie'].to_s.split(';').each do |pair|
          name, value = pair.split('=', 2)
          return value.to_s.strip if name.to_s.strip == cookie_name
        end
        nil
      end

      # Cookies are scoped by host, not by port; simultaneous Lich sessions
      # must not overwrite each other's authentication in the same browser.
      def cookie_name = "#{COOKIE_NAME}_#{port}"

      # Requires an exact allowlisted loopback host and listener port.
      # @return [Boolean]
      def host_allowed?(request)
        allowed_hosts.include?(request[:headers]['host'].to_s)
      end

      def allowed_hosts
        hosts = ["127.0.0.1:#{port}", "localhost:#{port}"]
        hosts << "[::1]:#{port}" if host == '::1'
        hosts
      end

      # Requires an exact HTTP loopback Origin including the service port.
      # @return [Boolean]
      def origin_allowed?(request)
        origin = request[:headers]['origin'].to_s
        allowed_hosts.any? { |allowed| origin == "http://#{allowed}" }
      end

      # Permits omitted Origin for ordinary GETs; supplied origins must match the service.
      # Other authentication, Host, and Fetch Metadata checks still apply.
      # @return [Boolean]
      def origin_allowed_if_present?(request)
        origin = request[:headers]['origin']
        origin.nil? || origin_allowed?(request)
      end

      # Allows cross-site top-level token redemption for file-bootstrap navigation.
      # All authenticated content retains same-origin Fetch Metadata checks.
      # @param request [Hash] parsed HTTP request
      # @return [Boolean] whether browser request metadata permits this route
      def fetch_metadata_allowed?(request)
        site = request[:headers]['sec-fetch-site']
        if request[:path] == '/auth' && site == 'cross-site'
          return request[:headers]['sec-fetch-mode'] == 'navigate' && request[:headers]['sec-fetch-dest'] == 'document'
        end
        return false if site && !%w[same-origin none].include?(site)

        mode = request[:headers]['sec-fetch-mode']
        return true unless mode
        return %w[websocket cors].include?(mode) if request[:path] == '/ws'
        return mode == 'navigate' if request[:path] == '/auth' || request[:path] == '/'

        %w[no-cors same-origin cors].include?(mode)
      end

      # Writes a bounded-handler response with common CSP, no-referrer, and nosniff headers.
      # Responses default to no-store and close the HTTP connection.
      # @param content_length [Integer, nil] length of a body the caller streams after the head
      # @param deadline [Float, nil] monotonic write deadline shared with a streamed body;
      #   nil allows RESPONSE_WRITE_TIMEOUT from now
      # @return [void]
      # @raise [Errno::ETIMEDOUT] when the peer stops reading past the deadline
      def respond(socket, status, reason, body, content_type: 'text/plain; charset=utf-8',
                  cache_control: 'no-store', extra_headers: [], content_length: nil, deadline: nil)
        headers = [
          "HTTP/1.1 #{status} #{reason}", "Content-Length: #{content_length || body.bytesize}",
          'Connection: close', "Cache-Control: #{cache_control}", 'Referrer-Policy: no-referrer',
          'X-Content-Type-Options: nosniff', "Content-Security-Policy: #{CSP}",
        ]
        headers << "Content-Type: #{content_type}" unless body.empty? && !content_length
        headers.concat(extra_headers)
        write_before(socket, headers.join("\r\n") + "\r\n\r\n" + body, deadline || (monotonic_time + RESPONSE_WRITE_TIMEOUT))
      end

      # Writes all bytes with nonblocking writes before a monotonic deadline.
      # @param bytes [String] response bytes
      # @param deadline [Float] monotonic time by which every byte is written
      # @return [void]
      # @raise [Errno::ETIMEDOUT] when the peer stops reading past the deadline
      def write_before(socket, bytes, deadline)
        offset = 0
        while offset < bytes.bytesize
          remaining = deadline - monotonic_time
          raise Errno::ETIMEDOUT, 'WebUI response write deadline' unless remaining.positive?

          written = socket.write_nonblock(bytes.byteslice(offset..), exception: false)
          if written == :wait_writable
            raise Errno::ETIMEDOUT, 'WebUI response write deadline' unless IO.select(nil, [socket], nil, remaining)
          else
            offset += written
          end
        end
      end

      def respond_error(socket, status, reason)
        respond(socket, status, reason, reason)
      end

      def expire_launch_tokens!
        now = monotonic_time
        @launch_tokens.delete_if { |_token, expiry| expiry < now }
      end

      # Accepts only local paths without browser-normalized authority delimiters.
      # @param target [Object] decoded redirect destination
      # @return [Boolean] whether the Location stays on this host and port
      def valid_redirect_target?(target)
        target.is_a?(String) && target.start_with?('/') && !target.start_with?('//') && !target.match?(/[\\\x00-\x20\x7f]/)
      end

      def loopback_address?(address)
        LOOPBACK_HOSTS.include?(address)
      end

      def url_host
        host == '::1' ? '[::1]' : host
      end

      def monotonic_time
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end

      def running_locked?
        @accept_thread&.alive? || false
      end

      def stopping?
        @mutex.synchronize { @stopping }
      end

      # Gives a host worker a bounded join before terminating a still-running thread.
      # A handler that calls stop runs on its own client worker; that thread is
      # skipped so the remaining workers are still joined and stop returns.
      # @return [void]
      def join_or_kill(thread)
        return if thread.nil? || thread == Thread.current

        thread.join(0.5)
        thread.kill if thread.alive?
      end

      def log(level, message)
        Diagnostics.log(@logger, level, message)
      end
    end
  end
end
