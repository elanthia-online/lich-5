# frozen_string_literal: true

require 'rspec'
require 'open3'
require 'rbconfig'

RSpec.describe 'Lich.msgbox GTK responses' do
  # lib/lich replaces database stubs shared by other GUI specs. Keep its load
  # isolated while exercising the actual helper, not a copied implementation.
  let(:harness) do
    <<~'RUBY'
      module Gtk
        module ResponseType
          OK, CANCEL, YES, NO = -5, -6, -8, -9
        end
        class Dialog
          MODAL = :modal
          RESPONSE_OK, RESPONSE_CANCEL, RESPONSE_YES, RESPONSE_NO = -5, -6, -8, -9
        end
        class MessageDialog
          BUTTONS_OK, BUTTONS_OK_CANCEL, BUTTONS_YES_NO = :ok, :ok_cancel, :yes_no
          ERROR, QUESTION, WARNING, INFO = :error, :question, :warning, :info
          attr_accessor :title
          def initialize(*); end
          def run
            raise 'test failure' if ARGV[1] == 'raise'
            ResponseType.const_get(ARGV[1].upcase)
          end
          def destroy
            puts 'destroyed'
          end
        end
      end
      LICH_VERSION = 'test'
      require ARGV[0]
      begin
        args = ARGV[2] == 'string' ? 'Unavailable frontend' : { message: 'Unavailable frontend' }
        puts Lich.msgbox(args).inspect
      rescue RuntimeError
        puts 'raised'
      end
    RUBY
  end

  %w[ok cancel yes no raise].each do |response|
    it "destroys the dialog for #{response} without relying on a run block" do
      stdout, stderr, status = Open3.capture3(
        RbConfig.ruby, '-e', harness, File.expand_path('../../lib/lich.rb', __dir__), response
      )
      expect(status.success?).to be(true), stderr
      expected = response == 'raise' ? 'raised' : ":#{response}"
      expect(stdout.lines.map(&:strip)).to eq(['destroyed', expected])
    end
  end

  it 'accepts a bare string as the message' do
    stdout, stderr, status = Open3.capture3(
      RbConfig.ruby, '-e', harness, File.expand_path('../../lib/lich.rb', __dir__), 'ok', 'string'
    )
    expect(status.success?).to be(true), stderr
    expect(stdout.lines.map(&:strip)).to eq(['destroyed', ':ok'])
  end
end

# Ruby on Windows starts with a Win32 module of its own (Win32::DllDirectory)
# and lib/init.rb adds Lich's message box to it later, after its lich.sav check.
RSpec.describe "Lich.msgbox when only Ruby's own Win32 module is defined" do
  let(:lich_rb) { File.expand_path('../../lib/lich.rb', __dir__) }
  let(:ruby_win32) { 'module Win32; module DllDirectory; end; end' }

  def run_child(script)
    Open3.capture3(RbConfig.ruby, '-e', script, lich_rb)
  end

  it 'does not raise and returns nil with no toolkit loaded' do
    stdout, stderr, status = run_child(<<~RUBY)
      #{ruby_win32}
      LICH_VERSION = 'test'
      require ARGV[0]
      puts "result=\#{Lich.msgbox(message: 'Startup failed', icon: :error).inspect}"
    RUBY

    expect(status.success?).to be(true), stderr
    expect(stdout.lines.map(&:strip)).to include('result=nil')
  end

  it 'says the native message box is not ready, and is ready once MB_OK is defined' do
    stdout, stderr, status = run_child(<<~RUBY)
      #{ruby_win32}
      LICH_VERSION = 'test'
      require ARGV[0]
      puts [Lich.win32_msgbox?, (Win32.const_set(:MB_OK, 0); Lich.win32_msgbox?)].inspect
    RUBY

    expect(status.success?).to be(true), stderr
    expect(stdout.strip).to eq('[false, true]')
  end
end
