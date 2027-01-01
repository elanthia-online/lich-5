# frozen_string_literal: true

require_relative '../spec_helper'
require 'ostruct'
require 'tmpdir'
require 'common/sharedbuffer'
require 'common/script_debug_log'
require 'games'

RSpec.describe Lich::GameBase::Game, 'silent script commands in script debug logs' do
  let(:socket) { double('game socket', puts: nil) }
  let(:log_root) { Dir.mktmpdir('lich-silent-debug-log-spec') }
  let(:debug_log) { Lich::Common::ScriptDebugLog }
  let(:logger) { OpenStruct.new(name: 'bigshot', vars: []) }

  before do
    stub_const('LOG_DIR', log_root)
    @old_socket = described_class.instance_variable_get(:@socket)
    @old_mutex = described_class.instance_variable_get(:@mutex)
    @old_prefix = $cmd_prefix
    described_class.instance_variable_set(:@socket, socket)
    described_class.instance_variable_set(:@mutex, Mutex.new)
    $cmd_prefix = '<c>'
    allow(described_class).to receive(:respond)
  end

  after do
    debug_log.close_all
    described_class.instance_variable_set(:@socket, @old_socket)
    described_class.instance_variable_set(:@mutex, @old_mutex)
    $cmd_prefix = @old_prefix
    Script.current = nil
    FileUtils.remove_entry(log_root) if File.directory?(log_root)
  end

  def log_text
    writer = debug_log.for(logger)
    writer.flush
    File.read(writer.path)
  end

  it "records a silent script's command in open debug logs without echoing it" do
    debug_log.open_for(logger)
    Script.current = OpenStruct.new(name: 'quiet', file_name: nil, silent: true)

    described_class.puts('search')

    expect(log_text).to match(/OUT  \[quiet\]>search$/)
    expect(described_class).not_to have_received(:respond)
    expect(socket).to have_received(:puts).with('<c>search')
  end

  it 'leaves a script that is not silent to the respond fan-out' do
    debug_log.open_for(logger)
    Script.current = OpenStruct.new(name: 'loud', file_name: nil, silent: false)
    allow(debug_log).to receive(:broadcast).and_call_original

    described_class.puts('search')

    expect(described_class).to have_received(:respond).with("[loud]>search\r\n")
    expect(debug_log).not_to have_received(:broadcast)
  end

  it 'does nothing extra for a silent script when no debug log is open' do
    Script.current = OpenStruct.new(name: 'quiet', file_name: nil, silent: true)
    allow(debug_log).to receive(:broadcast)

    described_class.puts('search')

    expect(debug_log).not_to have_received(:broadcast)
    expect(File.directory?(File.join(log_root, 'debug'))).to be false
  end
end
