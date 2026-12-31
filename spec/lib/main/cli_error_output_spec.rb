# frozen_string_literal: true

require 'rspec'

require_relative '../../login_spec_helper'
require_relative '../../../lib/main/arg_normalization'
require_relative '../../../lib/common/saga_managed_login'

# init.rb points $stderr at the debug log before argv_options.rb and main.rb
# run, so a command-line error written to $stderr never reaches the terminal.
# Each example lifts the shipping code out of its file (argv_options.rb and
# main.rb run at load time, as in cli_retired_entry_spec.rb), points $stderr at
# a stand-in debug log, and expects the message on file descriptor 2.
RSpec.describe 'command-line errors reach the terminal' do
  argv_source = File.read(File.expand_path('../../../lib/main/argv_options.rb', __dir__))
  normalize = argv_source[/^(?<ind>[ \t]*)begin\n[ \t]*ArgNormalization\.normalize!\(ARGV\)\n.*?^\k<ind>end\n/m]
  raise 'could not extract the ArgNormalization call from argv_options.rb' unless normalize

  main_source = File.read(File.expand_path('../../../lib/main/main.rb', __dir__))
  saga = main_source[/^(?<ind>[ \t]*)case saga_decision\.action\n.*?^\k<ind>end\n/m]
  raise 'could not extract the Saga decision branch from main.rb' unless saga

  login_result = main_source[/^(?<ind>[ \t]*)if launch_data_array\n.*?^\k<ind>end\n/m]
  raise 'could not extract the CLI login result check from main.rb' unless login_result

  # Evaluates the lifted argv_options.rb code where ArgNormalization resolves
  # as it does inside Lich::Main::ArgvOptions.
  argv_harness = Module.new do
    const_set(:ArgNormalization, Lich::Main::ArgNormalization)
  end

  let(:debug_log) { StringIO.new }

  before { allow(Lich).to receive(:log) }

  around do |example|
    original_argv = ARGV.dup
    begin
      example.run
    ensure
      ARGV.replace(original_argv)
    end
  end

  # Runs the block with $stderr pointed at the stand-in debug log, as init.rb leaves it.
  def with_debug_log
    original_stderr = $stderr
    $stderr = debug_log
    yield
  ensure
    $stderr = original_stderr
  end

  def expect_terminal_error(message, &block)
    expect {
      with_debug_log do
        expect(&block).to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
      end
    }.to output("error: #{message}\n").to_stderr_from_any_process
    expect(debug_log.string).to be_empty
  end

  it 'prints an invalid --headless option' do
    ARGV.replace(['--headless', '8000', '--headless', '8001'])

    expect_terminal_error('--headless may only be specified once') { argv_harness.module_eval(normalize, 'argv_options.rb') }
    expect(Lich).to have_received(:log).with('error: --headless may only be specified once')
  end

  it 'prints a failed Saga launch' do
    allow(Lich::Common::SagaManagedLogin).to receive(:launch).and_return(ok: false, error: 'Saga was not found')
    # locals the eval'd main.rb source reads
    saga_decision = Lich::Common::SagaManagedLogin::Decision.new(action: :launch, target: { character: 'Tsetem' })
    requested_character = 'Tsetem'

    expect_terminal_error('Failed to launch Saga: Saga was not found') { eval(saga, binding, 'main.rb') }
    expect(Lich).to have_received(:log).with('error: Failed to launch Saga: Saga was not found')
  end

  it 'prints a failed --login authentication' do
    # locals the eval'd main.rb source reads
    launch_data_array = nil
    requested_character = 'Tsetem'

    expect_terminal_error('failed to authenticate for Tsetem') { eval(login_result, binding, 'main.rb') }
    expect(Lich).to have_received(:log).with('error: CLI login failed for Tsetem')
  end
end
