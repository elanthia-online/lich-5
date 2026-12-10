# frozen_string_literal: true

require_relative '../../spec_helper'
require 'socket'
require 'timeout'
require 'webui/server'
require_relative '../../support/webui_socket_buffer'

RSpec.describe Lich::WebUI::Server::Connection do
  include WebUISocketBuffer

  def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  # Reassembles one unmasked, possibly fragmented server text message.
  def read_text(socket, seconds = 2)
    Timeout.timeout(seconds) do
      data = +''
      loop do
        frame = Lich::WebUI::WebSocket.read_frame(socket, require_mask: false, allow_fragments: true)
        data << frame.payload
        break data if frame.final
      end
    end
  end

  def stalled_pair
    sender, receiver = Socket.pair(:UNIX, :STREAM, 0)
    sender.setsockopt(Socket::SOL_SOCKET, Socket::SO_SNDBUF, 4096)
    [sender, receiver]
  end

  it 'returns to a broadcasting caller at once and still delivers to other viewers when one peer stops reading' do
    slow_sender, slow_receiver = stalled_pair
    fast_sender, fast_receiver = Socket.pair(:UNIX, :STREAM, 0)
    slow = described_class.new(slow_sender)
    fast = described_class.new(fast_sender)
    server = Lich::WebUI::Server.new(assets_dir: Dir.pwd, pages_provider: -> { [] }, message_handler: proc {})
    server.instance_variable_get(:@connections).push(slow, fast)
    large = JSON.generate(type: 'pages', pages: ['x' * (512 * 1024)])

    started = monotonic
    3.times { server.broadcast(large) }
    server.broadcast(type: 'pages', pages: ['last'])
    elapsed = monotonic - started

    expect(elapsed).to be < 1.0
    expect(3.times.map { read_text(fast_receiver) }).to all(eq(large))
    expect(JSON.parse(read_text(fast_receiver))).to eq('type' => 'pages', 'pages' => ['last'])
    expect(slow).to be_alive
  ensure
    [slow, fast].each { |connection| connection&.close }
    [slow_sender, slow_receiver, fast_sender, fast_receiver].each { |socket| socket&.close }
  end

  it 'writes queued messages in send order on one writer' do
    sender, receiver = Socket.pair(:UNIX, :STREAM, 0)
    connection = described_class.new(sender)
    messages = Array.new(20) { |index| JSON.generate(index: index, pad: 'p' * (index * 4096)) }
    messages.each { |message| expect(connection.send_text(message)).to be(true) }

    expect(messages.map { read_text(receiver) }).to eq(messages)
  ensure
    connection&.close
    sender&.close
    receiver&.close
  end

  it 'retires an overflowing connection and clears every undelivered message' do
    stub_const("#{described_class}::MAX_QUEUED_BYTES", 256 * 1024)
    sender, receiver = stalled_pair
    connection = described_class.new(sender)
    queue = connection.instance_variable_get(:@queue)
    retained = []
    allow(queue).to receive(:<<).and_wrap_original do |original, bytes|
      retained << bytes
      original.call(bytes)
    end

    results = Array.new(8) { connection.send_text('s' * (64 * 1024)) }

    expect(results).to include(false)
    expect(connection).not_to be_alive
    expect(connection.send_text('late')).to be(false)
    expect(retained).not_to be_empty
    Timeout.timeout(2) { sleep 0.005 until queue.empty? && retained.all?(&:empty?) }
    expect(retained).to all(be_empty)
  ensure
    connection&.close
    sender&.close
    receiver&.close
  end

  it 'still retires a peer that stops reading past the write deadline' do
    stub_const("#{described_class}::WRITE_TIMEOUT", 0.05)
    sender, receiver = stalled_pair
    fill_send_buffer(sender)
    connection = described_class.new(sender)

    expect(connection.send_text('x' * (1024 * 1024))).to be(true)
    Timeout.timeout(2) { sleep 0.005 while connection.alive? }
    expect(connection.send_text('late')).to be(false)
  ensure
    connection&.close
    sender&.close
    receiver&.close
  end

  # Holds the writer back until the example starts it, so what is queued is exact.
  def held_connection(socket, **options)
    writer = nil
    connection = described_class.new(socket, thread_factory: proc { |&drain| writer = drain }, **options)
    [connection, -> { Thread.new { writer.call } }]
  end

  describe 'superseding snapshots' do
    it 'drops an unstarted render when a newer one for the same key is queued, keeping messages between them' do
      sender, receiver = Socket.pair(:UNIX, :STREAM, 0)
      connection, start = held_connection(sender)
      key = Object.new
      old_render = JSON.generate(type: 'render', generation: 1)
      expect(connection.send_text(old_render, supersedes: key, order: 1)).to be(true)
      expect(connection.send_text(JSON.generate(type: 'refusal', request: 7))).to be(true)
      expect(connection.send_text(JSON.generate(type: 'render', generation: 2), supersedes: key, order: 2)).to be(true)
      expect(connection.instance_variable_get(:@queued_bytes)).to eq(connection.instance_variable_get(:@queue).sum(&:bytesize))
      writer = start.call

      expect(JSON.parse(read_text(receiver))).to eq('type' => 'refusal', 'request' => 7)
      expect(JSON.parse(read_text(receiver))).to eq('type' => 'render', 'generation' => 2)
      connection.send_text(JSON.generate(type: 'pages', pages: []))
      expect(JSON.parse(read_text(receiver))).to eq('type' => 'pages', 'pages' => [])
    ensure
      connection&.close
      writer&.join(2)
      sender&.close
      receiver&.close
    end

    it 'compares keys by identity, so equal keys for different attachments never replace each other' do
      sender, receiver = Socket.pair(:UNIX, :STREAM, 0)
      connection, start = held_connection(sender)
      connection.send_text(JSON.generate(page: 'a'), supersedes: +'page', order: 1)
      connection.send_text(JSON.generate(page: 'b'), supersedes: +'page', order: 2)
      writer = start.call

      expect([read_text(receiver), read_text(receiver)].map { |text| JSON.parse(text)['page'] }).to eq(%w[a b])
    ensure
      connection&.close
      writer&.join(2)
      sender&.close
      receiver&.close
    end

    it 'never drops a render the writer has started, even while its write is stalled' do
      sender, receiver = stalled_pair
      connection = described_class.new(sender)
      key = Object.new
      first = JSON.generate(type: 'render', generation: 1, pad: 'p' * (1024 * 1024))
      connection.send_text(first, supersedes: key, order: 1)
      Timeout.timeout(2) { sleep 0.005 until connection.instance_variable_get(:@queue).empty? }
      connection.send_text(JSON.generate(type: 'render', generation: 2), supersedes: key, order: 2)

      expect(JSON.parse(read_text(receiver, 5))['generation']).to eq(1)
      expect(JSON.parse(read_text(receiver))['generation']).to eq(2)
    ensure
      connection&.close
      sender&.close
      receiver&.close
    end

    it 'never replaces a newer queued render with an older one sent after it' do
      # Two refresh threads can finish serializing in either order. On the
      # fork's stress run, generation 22 replaced a queued 23; the browser
      # never got 23 and waited for it after every refusal named it.
      sender, receiver = Socket.pair(:UNIX, :STREAM, 0)
      connection, start = held_connection(sender)
      key = Object.new
      expect(connection.send_text(JSON.generate(type: 'render', generation: 23), supersedes: key, order: 23)).to be(true)
      expect(connection.send_text(JSON.generate(type: 'render', generation: 22), supersedes: key, order: 22)).to be(true)
      expect(connection.instance_variable_get(:@queue).size).to eq(1)
      writer = start.call

      expect(JSON.parse(read_text(receiver))['generation']).to eq(23)
      connection.send_text(JSON.generate(type: 'pages', pages: []))
      expect(JSON.parse(read_text(receiver))['type']).to eq('pages')
    ensure
      connection&.close
      writer&.join(2)
      sender&.close
      receiver&.close
    end

    it 'replaces a queued render with a later one of the same generation' do
      sender, receiver = Socket.pair(:UNIX, :STREAM, 0)
      connection, start = held_connection(sender)
      key = Object.new
      connection.send_text(JSON.generate(generation: 5, copy: 'first'), supersedes: key, order: 5)
      connection.send_text(JSON.generate(generation: 5, copy: 'second'), supersedes: key, order: 5)
      writer = start.call

      expect(JSON.parse(read_text(receiver))['copy']).to eq('second')
    ensure
      connection&.close
      writer&.join(2)
      sender&.close
      receiver&.close
    end

    it 'requires an Integer order with supersedes' do
      sender, receiver = Socket.pair(:UNIX, :STREAM, 0)
      connection, = held_connection(sender)
      expect { connection.send_text('{}', supersedes: Object.new) }.to raise_error(ArgumentError, /Integer order/)
    ensure
      connection&.close
      sender&.close
      receiver&.close
    end

    it 'does not count a superseded render against the queue limit' do
      stub_const("#{described_class}::MAX_QUEUED_BYTES", 300 * 1024)
      sender, receiver = Socket.pair(:UNIX, :STREAM, 0)
      connection, start = held_connection(sender)
      key = Object.new
      renders = Array.new(6) { |generation| JSON.generate(generation: generation, pad: 'p' * (100 * 1024)) }

      expect(renders.each_with_index.map { |render, generation| connection.send_text(render, supersedes: key, order: generation) }).to all(be(true))
      expect(connection).to be_alive
      writer = start.call
      expect(JSON.parse(read_text(receiver))['generation']).to eq(5)
    ensure
      connection&.close
      writer&.join(2)
      sender&.close
      receiver&.close
    end
  end

  describe 'retirement diagnostics' do
    it 'logs a warning when an overflowing queue retires the connection' do
      stub_const("#{described_class}::MAX_QUEUED_BYTES", 256 * 1024)
      sender, receiver = Socket.pair(:UNIX, :STREAM, 0)
      logged = []
      connection, = held_connection(sender, logger: ->(level, message) { logged << [level, message] })

      results = Array.new(5) { connection.send_text('s' * (64 * 1024), supersedes: Object.new, order: 1) }

      expect(results.last).to be(false)
      expect(connection).not_to be_alive
      expect(logged.size).to eq(1)
      expect(logged.first[0]).to eq(:warning)
      expect(logged.first[1]).to match(/connection retired: \d+ bytes would wait unsent, limit 262144/)
    ensure
      connection&.close
      sender&.close
      receiver&.close
    end

    it 'logs a warning once when a peer leaves a message unread past the write deadline' do
      stub_const("#{described_class}::WRITE_TIMEOUT", 0.05)
      sender, receiver = stalled_pair
      fill_send_buffer(sender)
      logged = []
      connection = described_class.new(sender, logger: ->(level, message) { logged << [level, message] })

      connection.send_text('x' * (1024 * 1024))
      Timeout.timeout(2) { sleep 0.005 while connection.alive? }

      expect(logged).to eq([[:warning, 'WebUI viewer connection retired: a message stayed unread for 0.05s']])
    ensure
      connection&.close
      sender&.close
      receiver&.close
    end

    it 'logs nothing when a peer simply goes away' do
      # A departed peer fails the write at once (EPIPE); a socket pair whose
      # reader closed does not do that on Windows, so model the failure itself.
      departed = Object.new
      def departed.write_nonblock(*) = raise(Errno::EPIPE)
      def departed.shutdown(*) = nil
      logged = []
      connection = described_class.new(departed, logger: ->(level, message) { logged << [level, message] })
      connection.send_text('x' * 1024)
      Timeout.timeout(2) { sleep 0.005 while connection.alive? }

      expect(logged).to be_empty
    ensure
      connection&.close
    end
  end

  it 'bounds outbound messages by the render budget, not the client message budget' do
    sender, receiver = Socket.pair(:UNIX, :STREAM, 0)
    connection = described_class.new(sender)
    limit = Lich::WebUI::Protocol::MAX_RENDER_BYTES
    expect(limit).to be > Lich::WebUI::Protocol::MAX_MESSAGE_BYTES

    reader = Thread.new { read_text(receiver, 5) }
    expect(connection.send_text('r' * limit)).to be(true)
    expect(reader.join(5)&.value&.bytesize).to eq(limit)
    expect { connection.send_text('r' * (limit + 1)) }.to raise_error(Lich::WebUI::Protocol::Refusal) { |error|
      expect(error.reason).to eq(:frame_size)
      expect(error.message).to include(limit.to_s, 'reduce page content')
    }
    expect(connection).to be_alive
  ensure
    reader&.kill&.join
    connection&.close
    sender&.close
    receiver&.close
  end
end
