# frozen_string_literal: true

require 'securerandom'
require 'socket'
require_relative '../errors'
require_relative '../host_thread'
require_relative '../protocol'
require_relative '../websocket'

module Lich
  module WebUI
    class Server
      # Authenticated WebSocket connection. The viewer id is generated server-side.
      # Sends are queued and written in order by one host-owned writer, so a slow
      # peer delays only its own messages, never the caller or other viewers.
      # A render is a complete page snapshot, so a newer render for the same
      # attachment replaces an older one the writer has not started, instead of
      # queueing a second full page behind it.
      class Connection
        WRITE_TIMEOUT = 10.0
        # Encoded bytes a peer may leave unread before it is disconnected: two
        # largest renders plus framing. Overflow retires the connection rather
        # than silently dropping one message from an ordered stream.
        MAX_QUEUED_BYTES = (2 * Protocol::MAX_RENDER_BYTES) + 65_536

        attr_reader :socket, :viewer_id

        # Wraps an accepted socket with server-generated viewer identity and an ordered writer.
        # @param socket [Socket] accepted WebSocket transport
        # @param thread_factory [#call] creates the host-owned writer thread
        # @param logger [#call, nil] diagnostic sink accepting level and message
        # @return [Connection] initialized transport with its own writer lock
        def initialize(socket, thread_factory: HostThread.method(:start), logger: nil)
          @socket = socket
          @logger = logger
          @viewer_id = "viewer-#{SecureRandom.hex(16)}"
          @write_mutex = Mutex.new
          @queue_mutex = Mutex.new
          @queue_ready = ConditionVariable.new
          @queue = []
          @superseding = {}.compare_by_identity
          @queued_bytes = 0
          @alive = true
          @writer = thread_factory.call { drain }
        end

        # Reports whether this transport has been marked open.
        # @return [Boolean]
        def alive? = @alive

        # Names this transport by class, viewer id and liveness only. The default
        # inspect would print the socket and every queued outbound frame, including
        # an attach reply's resume token. Ruby's pp prints through it too.
        # @return [String] bounded inspection text
        def inspect
          "#<#{self.class.name} viewer_id=#{viewer_id.inspect} alive=#{@alive.inspect}>"
        end

        # Serializes as the same opaque summary as inspect, so YAML never prints
        # the queued frames or walks the socket behind it.
        # @param coder [Psych::Coder] coder receiving the scalar
        # @return [void]
        def encode_with(coder)
          coder.scalar = inspect
        end

        # Queues a text message using the transport's bounded fragmentation encoder.
        # Outbound messages share the render budget (Protocol::MAX_RENDER_BYTES),
        # not the 2 MiB client message budget.
        # With supersedes, an earlier message queued under the same key that the
        # writer has not started is discarded, and this one joins the queue's end.
        # Only complete snapshots (renders) may use it: messages queued between the
        # two keep their order, and the newer snapshot still follows all of them.
        # Snapshots can be sent out of order (two refresh threads finishing in
        # either order), so one never replaces a newer one: an older snapshot
        # arriving while a newer one is queued is dropped instead.
        # @param payload [String] JSON message text
        # @param supersedes [Object, nil] identity key (compared by identity) of a
        #   replaceable snapshot, such as the viewer attachment a render is for
        # @param order [Integer] the snapshot's position, such as its generation;
        #   required with supersedes
        # @return [Boolean] whether the message was queued, or covered by a newer
        #   queued snapshot; false once retired
        # @raise [Protocol::Refusal] when the message exceeds Protocol::MAX_RENDER_BYTES
        # @raise [ArgumentError] when supersedes is given without an Integer order
        def send_text(payload, supersedes: nil, order: nil)
          raise ArgumentError, 'a superseding message needs an Integer order' if supersedes && !order.is_a?(Integer)
          if payload.to_s.bytesize > Protocol::MAX_RENDER_BYTES
            raise Protocol::Refusal.new(:frame_size,
                                        "outbound message exceeds #{Protocol::MAX_RENDER_BYTES} bytes; reduce page content")
          end

          enqueue(WebSocket.encode_text_message(payload), supersedes, order)
        end

        # Queues a pong control frame behind earlier messages on the same writer.
        # @param payload [String] ping payload to echo
        # @return [Boolean] whether the frame was queued
        def send_pong(payload)
          enqueue(WebSocket.encode_frame(payload, opcode: WebSocket::OPCODE_PONG))
        end

        # Queues a ping control frame used for idle-connection liveness.
        # @param payload [String] opaque payload of at most 125 bytes
        # @return [Boolean] whether the frame was queued
        def send_ping(payload = '')
          enqueue(WebSocket.encode_frame(payload, opcode: WebSocket::OPCODE_PING))
        end

        # Sends a best-effort normal Close frame, then shuts down the socket.
        # Never waits for a busy writer or appends a control frame inside a data
        # frame. A blocked/broken connection is instead retired immediately.
        # Undelivered queued messages are discarded and their bytes cleared.
        # @return [nil] after shutdown, including repeated calls
        def close
          return unless @alive

          locked = @write_mutex.try_lock
          if locked
            frame = WebSocket.encode_frame([1000].pack('n'), opcode: WebSocket::OPCODE_CLOSE)
            @socket.write_nonblock(frame, exception: false)
          end
          nil
        rescue IOError, SystemCallError
          nil
        ensure
          abort_connection
          @write_mutex.unlock if locked
        end

        private

        # Appends encoded bytes to the bounded queue and wakes the writer.
        # A superseded snapshot is removed first, so its bytes do not count
        # against the limit the replacement is checked against.
        # @param bytes [String] encoded frame bytes owned by this connection
        # @param key [Object, nil] identity of a replaceable snapshot
        # @param order [Integer, nil] the snapshot's position under key
        # @return [Boolean] whether the bytes were queued or covered
        # @api private
        def enqueue(bytes, key = nil, order = nil)
          overflow = @queue_mutex.synchronize do
            next nil unless @alive

            if key && (queued = @superseding[key]) && queued.last > order
              :covered
            else
              discard_superseded(key) if key
              enqueue_locked(bytes, key, order)
            end
          end
          if overflow == :covered
            bytes.clear
            return true
          end
          if overflow.nil? || overflow
            bytes.clear
            if overflow
              log(:warning, "WebUI viewer connection retired: #{overflow} bytes would wait unsent, limit #{MAX_QUEUED_BYTES}")
              abort_connection
            end
            return false
          end
          true
        end

        # Appends bytes unless they would overflow the queue. Caller holds @queue_mutex.
        # @param bytes [String] encoded frame bytes
        # @param key [Object, nil] identity of a replaceable snapshot
        # @param order [Integer, nil] the snapshot's position under key
        # @return [Integer, false] the would-be queued bytes on overflow, else false
        # @api private
        def enqueue_locked(bytes, key, order)
          return @queued_bytes + bytes.bytesize if @queued_bytes + bytes.bytesize > MAX_QUEUED_BYTES

          @queue << bytes
          @queued_bytes += bytes.bytesize
          @superseding[key] = [bytes, order] if key
          @queue_ready.signal
          false
        end

        # Drops the queued, unstarted snapshot held under key. Caller holds @queue_mutex.
        # @param key [Object] identity of the replaceable snapshot
        # @return [void]
        # @api private
        def discard_superseded(key)
          previous, = @superseding.delete(key)
          return unless previous

          index = @queue.index { |queued| queued.equal?(previous) }
          return unless index

          @queue.delete_at(index)
          @queued_bytes -= previous.bytesize
          previous.clear
        end

        # Writes queued messages in order until the connection is retired.
        # @return [void]
        # @api private
        def drain
          loop do
            bytes = @queue_mutex.synchronize do
              @queue_ready.wait(@queue_mutex) while @alive && @queue.empty?
              next nil unless @alive

              item = @queue.shift
              @queued_bytes -= item.bytesize
              # The writer owns it now; a later snapshot queues behind it.
              @superseding.delete_if { |_key, (queued, _order)| queued.equal?(item) }
              item
            end
            break unless bytes

            written = write(bytes)
            bytes.clear
            break unless written
          end
        ensure
          abort_connection
        end

        # Serializes a complete outbound message within a bounded write deadline.
        # If cancellation unwinds an admitted writer, retire the incomplete stream
        # before releasing its lock so later writers cannot append corrupt frames.
        # @param bytes [String] encoded WebSocket frame bytes
        # @return [Boolean] whether the whole message was written
        # @api private
        def write(bytes)
          return false unless @alive

          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + WRITE_TIMEOUT
          locked = false
          until (locked = @write_mutex.try_lock)
            remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
            return failed_write if !@alive || remaining <= 0

            sleep([remaining, 0.005].min)
          end
          offset = 0
          while offset < bytes.bytesize
            remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
            return failed_write if !@alive
            return timed_out_write if remaining <= 0

            written = @socket.write_nonblock(bytes.byteslice(offset..), exception: false)
            if written == :wait_writable
              return timed_out_write unless IO.select(nil, [@socket], nil, remaining)
            elsif written.positive?
              offset += written
            else
              return failed_write
            end
          end
          completed = true
        rescue IOError, SystemCallError
          failed_write
        ensure
          if locked
            abort_connection unless completed
            @write_mutex.unlock
          end
        end

        # Retires failed writes without attempting another frame on the stream.
        # @return [false] delivery failed
        # @api private
        def failed_write
          abort_connection
          false
        end

        # Retires a peer that left a message unread past WRITE_TIMEOUT, and says so.
        # @return [false] delivery failed
        # @api private
        def timed_out_write
          log(:warning, "WebUI viewer connection retired: a message stayed unread for #{WRITE_TIMEOUT}s") if @alive
          failed_write
        end

        # Reports a retirement through the server's diagnostic sink, if one was given.
        # @param level [Symbol] diagnostic severity
        # @param message [String] formatted diagnostic text
        # @return [void]
        # @api private
        def log(level, message)
          Diagnostics.log(@logger, level, message) if @logger
        end

        # Ends transport I/O without acquiring the writer's lock or sending bytes.
        # @return [nil] after socket shutdown or an already-closed socket
        # @api private
        def abort_connection
          discarded = @queue_mutex.synchronize do
            @alive = false
            @queued_bytes = 0
            @superseding.clear
            @queue_ready.broadcast
            @queue.slice!(0..)
          end
          discarded.each(&:clear)
          @socket.shutdown(Socket::SHUT_RDWR)
          nil
        rescue IOError, SystemCallError
          nil
        end
      end
    end
  end
end
