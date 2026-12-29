# frozen_string_literal: true

require 'rspec'
require_relative '../../../lib/common/windows_native'

RSpec.describe Lich::Common::WindowsNative do
  # Text as the W functions receive it: NUL-terminated UTF-16LE.
  def wide(text)
    "#{text}\0".encode(Encoding::UTF_16LE)
  end

  describe '.message_box' do
    # Stands in for the user32 binding: records each MessageBoxW call and
    # answers with +result+, as the real function returns the button ID.
    def stub_user32(result)
      calls = []
      user32 = Module.new
      user32.define_singleton_method(:MessageBoxW) do |*args|
        calls << args
        result
      end
      allow(described_class).to receive(:user32).and_return(user32)
      calls
    end

    it 'passes the text and caption as NUL-terminated UTF-16LE, with OK and no icon by default' do
      calls = stub_user32(1)

      expect(described_class.message_box(message: 'hello', title: 'Lich vtest')).to eq(:ok)
      expect(calls).to eq([[nil, wide('hello'), wide('Lich vtest'), 0x00]])
      expect(calls.first[1].bytes.last(2)).to eq([0, 0])
    end

    it 'keeps text outside the ANSI code page' do
      calls = stub_user32(1)
      # C:\Users\Jos<e-acute>\Lich5 <em dash> <two CJK characters>
      text = "C:\\Users\\Jos#{[0xE9].pack('U')}\\Lich5 #{[0x2014, 0x65E5, 0x672C].pack('U*')}"

      described_class.message_box(message: text, title: 't')

      expect(calls.first[1].encode(Encoding::UTF_8)).to eq("#{text}\0")
    end

    {
      [:ok_cancel, :error] => 0x01 | 0x10,
      [:yes_no, :question] => 0x04 | 0x20,
      [:ok, :warning]      => 0x00 | 0x30,
      [:retry, :info]      => 0x00,
      [nil, nil]           => 0x00
    }.each do |(buttons, icon), type|
      it "combines buttons #{buttons.inspect} and icon #{icon.inspect} into uType 0x#{type.to_s(16)}" do
        calls = stub_user32(1)

        described_class.message_box(message: 'm', title: 't', buttons: buttons, icon: icon)

        expect(calls.last.last).to eq(type)
      end
    end

    { 1 => :ok, 2 => :cancel, 6 => :yes, 7 => :no, 0 => nil, 3 => nil }.each do |code, response|
      it "answers #{response.inspect} when MessageBox returns #{code}" do
        stub_user32(code)

        expect(described_class.message_box(message: 'm', title: 't', buttons: :yes_no)).to eq(response)
      end
    end

    it 'shows the text of a message that is not a String (an exception, say)' do
      calls = stub_user32(1)

      described_class.message_box(message: RuntimeError.new('boom'), title: :caption)

      expect(calls.last[1..2]).to eq([wide('boom'), wide('caption')])
    end
  end

  describe '.shell_execute' do
    # Stands in for the shell32 binding: records each ShellExecuteW call and
    # answers with +result+, as the real function returns its status.
    def stub_shell32(result)
      calls = []
      shell32 = Module.new
      shell32.define_singleton_method(:ShellExecuteW) do |*args|
        calls << args
        result
      end
      allow(described_class).to receive(:shell32).and_return(shell32)
      calls
    end

    it 'passes the verb, file, parameters and directory as UTF-16LE, with a normal window' do
      calls = stub_shell32(42)

      described_class.shell_execute(operation: 'runas', file: 'Launcher.exe', parameters: '/S C:\\SGE.sal',
                                    directory: 'C:\\Simu\\')

      expect(calls).to eq([[nil, wide('runas'), wide('Launcher.exe'), wide('/S C:\\SGE.sal'), wide('C:\\Simu\\'), 1]])
    end

    it 'passes nil (a NULL pointer) for parameters and directory not given' do
      calls = stub_shell32(42)

      described_class.shell_execute(operation: 'open', file: 'notes.txt')

      expect(calls).to eq([[nil, wide('open'), wide('notes.txt'), nil, nil, 1]])
    end

    it 'keeps a launcher path outside the ANSI code page, as the registry returns it (UTF-8)' do
      calls = stub_shell32(42)
      directory = "C:\\Spiele\\Simutronics #{[0xFC].pack('U')}\\"

      described_class.shell_execute(operation: 'runas', file: 'Launcher.exe', directory: directory)

      expect(calls.first[4].encode(Encoding::UTF_8)).to eq("#{directory}\0")
    end

    { 42 => true, 33 => true, 32 => false, 2 => false, 0 => false }.each do |code, success|
      it "reports #{success ? 'success' : 'failure'} for result #{code}" do
        stub_shell32(code)

        result = described_class.shell_execute(operation: 'open', file: 'x')

        expect(result.code).to eq(code)
        expect(result.success?).to be(success)
      end
    end

    it 'carries the Win32 error Fiddle saved after the call' do
      require 'fiddle'
      stub_shell32(2)
      allow(Fiddle).to receive(:win32_last_error).and_return(1223)

      expect(described_class.shell_execute(operation: 'runas', file: 'x').last_error).to eq(1223)
    end

    it 'has no last error where Fiddle records none', unless: Gem.win_platform? do
      stub_shell32(2)

      expect(described_class.shell_execute(operation: 'open', file: 'x').last_error).to be_nil
    end
  end

  describe '.wide' do
    it 'is nil (a NULL pointer) for nil' do
      expect(described_class.wide(nil)).to be_nil
    end

    it 'replaces bytes that are not valid text instead of raising' do
      replacement = [0xFFFD].pack('U')
      high_byte = [0xFF].pack('C')
      binary = "bad #{high_byte} byte".b
      broken_utf8 = "bad #{high_byte} utf8".force_encoding(Encoding::UTF_8)

      expect(described_class.wide(binary).encode(Encoding::UTF_8)).to eq("bad #{replacement} byte\0")
      expect(described_class.wide(broken_utf8).encode(Encoding::UTF_8)).to eq("bad #{replacement} utf8\0")
    end
  end

  # The real bindings on a Windows runner (Windows File Handoff workflow):
  # user32 and shell32 load and their functions resolve. Calling them would
  # wait for a click or start a program.
  describe 'the native bindings', if: Gem.win_platform? do
    it 'resolves MessageBoxW' do
      expect(described_class.send(:user32)).to respond_to(:MessageBoxW)
    end

    it 'resolves ShellExecuteW' do
      expect(described_class.send(:shell32)).to respond_to(:ShellExecuteW)
    end
  end
end
