# frozen_string_literal: true

require 'rspec'

require_relative '../../login_spec_helper'
require_relative '../../../lib/common/authentication/login_helpers'
require_relative '../../../lib/common/authentication/cli'

# main.rb runs at load time, so (as in fe_version_spec.rb) the CLI login call is
# lifted out of the shipping source and evaluated with the locals it reads.
# main.rb prints the reason CLI.execute raises for a retired saved entry, once,
# instead of the generic "failed to authenticate" line.
RSpec.describe 'main.rb CLI login of a retired saved entry' do
  source = File.read(File.expand_path('../../../lib/main/main.rb', __dir__))
  login = source[/^(?<ind>[ \t]*)launch_data_array = if new_character_login.*?^\k<ind>end\n/m]
  raise 'could not extract the CLI login call from main.rb' unless login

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
      expect { eval(login, binding, 'main.rb') }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
    }.to output("error: #{message}\n").to_stderr
  end
end
