# frozen_string_literal: true

require 'rspec'
require_relative '../../../../lib/common/gui/utilities'

RSpec.describe Lich::Common::GUI::Utilities do
  describe '.game_code_to_realm' do
    # webui_launcher_redux_spec.rb checks these against WebUILauncher::GAME_REALMS.
    it 'labels every live instance' do
      labels = %w[GS3 GSF GST DR DRX DRF DRT].to_h { |code| [code, described_class.game_code_to_realm(code)] }

      expect(labels).to eq(
        'GS3' => 'GS Prime', 'GSF' => 'GS Shattered', 'GST' => 'GS Test',
        'DR' => 'DR Prime', 'DRX' => 'DR Platinum', 'DRF' => 'DR Fallen', 'DRT' => 'DR Test'
      )
    end

    # GemStone Platinum is shut down; a saved entry that still carries its code
    # is shown by that code, and Play refuses it with the reason.
    it 'shows a saved entry on a shut-down instance by its game code' do
      expect(described_class.game_code_to_realm('GSX')).to eq('GSX')
    end
  end

  # realm_to_game_code had no callers in Lich, gs-scripts or dr-scripts. Its
  # only conceivable user, the saved-login tab's Add Character pane, is never
  # packed into the window and its callback does nothing.
  it 'no longer defines realm_to_game_code' do
    expect(described_class).not_to respond_to(:realm_to_game_code)
  end
end
