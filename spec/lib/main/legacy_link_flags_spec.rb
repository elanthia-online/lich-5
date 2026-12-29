# frozen_string_literal: true

require 'rspec'
require 'stringio'
require_relative '../../../lib/main/legacy_link_flags'

RSpec.describe Lich::Main::LegacyLinkFlags do
  let(:flags) { %w[--link-to-sge --unlink-from-sge --link-to-sal --unlink-from-sal --install --uninstall] }
  let(:logged) { [] }

  # A stdout that is, or is not, a terminal.
  def terminal(tty)
    io = StringIO.new
    io.define_singleton_method(:isatty) { tty }
    io
  end

  before do
    lich = Module.new
    log = logged
    lich.define_singleton_method(:log) { |message| log << message }
    stub_const('Lich', lich)
  end

  describe '.deprecated?' do
    it 'matches each of the six link flags exactly' do
      expect(flags.map { |flag| described_class.deprecated?(flag) }).to all(be(true))
    end

    it 'does not match other arguments, other spellings, or values' do
      %w[--link-to-sge=1 --LINK-TO-SGE --install-dir --sal --linked -g --unlink].each do |arg|
        expect(described_class.deprecated?(arg)).to be(false), arg
      end
    end
  end

  describe '.deprecation_message' do
    it 'names the flag, says it will be removed, offers what replaces it and links the issue' do
      message = described_class.deprecation_message('--link-to-sal')

      expect(message).to start_with('warning: --link-to-sal is deprecated and will be removed')
      expect(message).to include('Lich login window', 'Saga', 'https://github.com/elanthia-online/lich-5/issues/2388')
    end

    it 'tells a user who linked Lich earlier how to undo it while the flags still exist' do
      expect(described_class.deprecation_message('--link-to-sge')).to include('run Lich once with --uninstall')
    end
  end

  describe '.warn_if_deprecated' do
    it 'logs the warning and prints it to a terminal' do
      out = terminal(true)

      expect(described_class.warn_if_deprecated('--install', out: out)).to be(true)

      expect(logged).to eq([described_class.deprecation_message('--install')])
      expect(out.string).to eq("#{described_class.deprecation_message('--install')}\n")
    end

    it 'only logs when stdout is not a terminal (rubyw, a shortcut)' do
      out = terminal(false)

      described_class.warn_if_deprecated('--uninstall', out: out)

      expect(logged).to eq([described_class.deprecation_message('--uninstall')])
      expect(out.string).to be_empty
    end

    it 'writes nothing for any other argument' do
      out = terminal(true)

      expect(described_class.warn_if_deprecated('--reconnect', out: out)).to be(false)

      expect(logged).to be_empty
      expect(out.string).to be_empty
    end
  end
end
