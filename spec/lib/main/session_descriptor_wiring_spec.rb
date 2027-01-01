# frozen_string_literal: true

require 'rspec'

# main.rb runs at load time, so (as in script_list_feed_wiring_spec.rb) its
# session descriptor wiring is checked against the shipping source.
#
# A session descriptor (Frontend.create_session_file) tells other programs
# "you can attach to this Lich here". Two listeners write one:
#
# * the primary frontend listener, during a launch, so a frontend that cannot
#   take the port on its command line (Mudlet) can find it (#733). That
#   listener closes once the launched frontend connects, and a launch that
#   times out exits before the client thread (whose ensure removes the
#   descriptor) exists, so the descriptor must be removed when the wait for
#   the frontend ends, before either path closes the listener (#2555);
# * the detachable listener, which stays open for the whole session.
RSpec.describe 'session descriptor wiring (main.rb)' do
  main_source = File.read(File.expand_path('../../../lib/main/main.rb', __dir__))

  # Character offsets of each call to +method+ on a source line, ignoring
  # comments.
  # @return [Array<Integer>]
  def self.call_offsets(source, method)
    offsets = []
    position = 0
    source.each_line do |line|
      code = line.sub(/#.*\z/m, '')
      column = code =~ /\b#{method}\b/
      offsets << position + column if column
      position += line.length
    end
    offsets
  end

  line_of = ->(offset) { main_source[0...offset].count("\n") + 1 }

  creates = call_offsets(main_source, 'create_session_file')
  cleanups = call_offsets(main_source, 'cleanup_session_file')
  detachable_start = main_source.index('detachable_client_thread = Thread.new {')
  detachable_end = main_source.index('detachable_client_thread = nil')
  primary_accept = main_source.index('accepted_socket, = listener.accept')
  primary_wait = main_source.index("Lich.log 'info: waiting for client to connect...'")
  # The wait ends here: either the frontend connected or the 30 s loop ran out.
  primary_wait_end = main_source.index('accept_thread.kill if accept_thread.status', primary_wait.to_i)
  primary_timeout = main_source.index('unless $_CLIENT_', primary_wait_end.to_i)
  primary_connected = main_source.index("Lich.log 'info: connected'")
  primary_creates = creates.select { |offset| offset > primary_accept.to_i && offset < primary_wait.to_i }

  it 'finds the landmarks it checks against' do
    expect([detachable_start, detachable_end, primary_accept, primary_wait, primary_wait_end, primary_timeout, primary_connected])
      .to all(be_an(Integer))
    expect(primary_accept).to be < primary_wait
    expect(primary_wait).to be < primary_wait_end
    expect(primary_wait_end).to be < primary_timeout
    expect(primary_timeout).to be < primary_connected
    expect(detachable_start).to be < detachable_end
  end

  it 'still writes descriptors from the detachable listener' do
    expect(creates.count { |offset| offset > detachable_start && offset < detachable_end }).to be_positive
  end

  it 'writes one descriptor for the primary listener while it waits for the launched frontend (#733)' do
    expect(primary_creates.size).to eq(1)
  end

  it 'writes descriptors nowhere else' do
    outside = creates.reject do |offset|
      (offset > detachable_start && offset < detachable_end) || primary_creates.include?(offset)
    end
    lines = outside.map { |offset| line_of.call(offset) }
    expect(lines).to be_empty, "create_session_file called at main.rb line(s) #{lines.join(', ')}"
  end

  # Removing it earlier, while the frontend may still be reading the port,
  # would break the launch the descriptor is for; later would leave it behind
  # on the timeout path.
  it 'removes the primary descriptor only once the wait ends, before the timeout and connected paths close the listener (#2555)' do
    removal = cleanups.find { |offset| offset > primary_creates.first.to_i }
    expect(removal).not_to be_nil, 'no cleanup_session_file after the primary write'
    expect(removal).to be > primary_wait_end,
                       "first cleanup_session_file after the primary write (line #{line_of.call(removal)}) runs " \
                       "before the wait ends (line #{line_of.call(primary_wait_end)})"
    expect(removal).to be < primary_timeout,
                       "first cleanup_session_file after the primary write (line #{line_of.call(removal)}) runs " \
                       "after the timeout branch starts (line #{line_of.call(primary_timeout)})"
  end
end
