# frozen_string_literal: true

require 'rspec'

require_relative '../../login_spec_helper'
require_relative '../../../lib/common/authentication/login_helpers'
require_relative '../../../lib/common/authentication/cli'
require_relative '../../../lib/common/saga_managed_login'

# main.rb runs at load time, so (as in fe_version_spec.rb) the CLI login call is
# lifted out of the shipping source and evaluated with the locals it reads.
# main.rb prints the reason CLI.execute raises for a retired saved entry, once,
# instead of the generic "failed to authenticate" line.
#
# init.rb points $stderr at the debug log before main.rb runs, so the reason
# must go to the STDERR constant to reach the terminal. Each example points
# $stderr at a stand-in debug log and expects the reason on file descriptor 2.
RSpec.describe 'main.rb CLI login of a retired saved entry' do
  source = File.read(File.expand_path('../../../lib/main/main.rb', __dir__))
  login = source[/^(?<ind>[ \t]*)launch_data_array = if new_character_login.*?^\k<ind>end\n/m]
  raise 'could not extract the CLI login call from main.rb' unless login
  saga = source[/^(?<ind>[ \t]*)case saga_decision\.action\n.*?^\k<ind>end\n/m]
  raise 'could not extract the Saga decision branch from main.rb' unless saga

  let(:debug_log) { StringIO.new }

  # Runs the block with $stderr pointed at the stand-in debug log, as init.rb leaves it.
  def with_debug_log
    original_stderr = $stderr
    $stderr = debug_log
    yield
  ensure
    $stderr = original_stderr
  end

  before do
    stub_const('DATA_DIR', '/saved') unless defined?(DATA_DIR)
    allow(Lich).to receive(:log)
    @argv_options = {}
  end

  it 'exits 1 with only the reason' do
    message = 'GemStone IV Platinum (GSX) has been shut down, so Lich can no longer log in to it. ' \
              'Remove Platchar from your saved entries.'
    allow(Lich::Common::Authentication::CLI).to receive(:execute)
      .and_raise(Lich::Common::Authentication::RetiredGameCodeError, message)
    # locals the eval'd main.rb source reads
    new_character_login = false
    requested_character = 'Platchar'
    requested_instance = :__unset
    lookup_frontend = :__unset
    requested_custom_launch = :__unset

    expect {
      with_debug_log do
        expect { eval(login, binding, 'main.rb') }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
      end
    }.to output("error: #{message}\n").to_stderr_from_any_process
    expect(debug_log.string).to be_empty
  end

  # SagaManagedLogin.cli_decision returns :error for a retired Saga-managed entry.
  it 'exits 1 with the reason for a retired Saga-managed entry' do
    message = 'GemStone IV Platinum (GSX) has been shut down, so Lich can no longer log in to it. ' \
              'Remove Sagaplat from your saved entries.'
    # locals the eval'd main.rb source reads
    saga_decision = Lich::Common::SagaManagedLogin::Decision.new(action: :error, error: message)

    expect {
      with_debug_log do
        expect { eval(saga, binding, 'main.rb') }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
      end
    }.to output("error: #{message}\n").to_stderr_from_any_process
    expect(debug_log.string).to be_empty
    expect(Lich).to have_received(:log).with("error: #{message}")
  end
end
