# frozen_string_literal: true

require 'rspec'

# main.rb runs at load time, so (as in script_list_feed_wiring_spec.rb) its
# session descriptor wiring is checked against the shipping source.
#
# A session descriptor (Frontend.create_session_file) tells other programs
# "you can attach to this Lich here". Only the detachable listener stays open
# for the whole session; the primary frontend listener closes as soon as the
# frontend Lich launched connects, and a launch that times out exits before
# the client thread (whose ensure removes the descriptor) exists. So only the
# detachable listener may write one (#2555).
RSpec.describe 'session descriptor wiring (main.rb)' do
  main_source = File.read(File.expand_path('../../../lib/main/main.rb', __dir__))

  # Source lines that call create_session_file, ignoring comments.
  # @return [Array<Integer>] character offsets of each call
  def self.call_offsets(source)
    offsets = []
    position = 0
    source.each_line do |line|
      code = line.sub(/#.*\z/m, '')
      offsets << position + code.index('create_session_file(') if code.include?('create_session_file(')
      position += line.length
    end
    offsets
  end

  calls = call_offsets(main_source)
  detachable_start = main_source.index('detachable_client_thread = Thread.new {')
  detachable_end = main_source.index('detachable_client_thread = nil')
  primary_accept = main_source.index('accepted_socket, = listener.accept')
  primary_connected = main_source.index("Lich.log 'info: connected'")

  it 'finds the landmarks it checks against' do
    expect([detachable_start, detachable_end, primary_accept, primary_connected]).to all(be_an(Integer))
    expect(primary_accept).to be < primary_connected
    expect(detachable_start).to be < detachable_end
  end

  it 'still writes descriptors from the detachable listener' do
    expect(calls).not_to be_empty
  end

  it 'writes descriptors only inside the detachable listener thread' do
    outside = calls.reject { |offset| offset > detachable_start && offset < detachable_end }
    lines = outside.map { |offset| main_source[0...offset].count("\n") + 1 }
    expect(lines).to be_empty, "create_session_file called outside the detachable listener at main.rb line(s) #{lines.join(', ')}"
  end

  it 'writes no descriptor for the primary listener, so a launch that times out leaves none behind' do
    expect(calls.select { |offset| offset > primary_accept && offset < primary_connected }).to be_empty
  end
end
