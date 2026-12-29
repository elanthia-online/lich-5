# frozen_string_literal: true

require 'rspec'

# lib/lich.rb needs the full runtime (SQLite settings, Gtk, ...), so the two
# host/port helpers are lifted out of the shipping source into a harness.
RSpec.describe 'Lich.fix_game_host_port and Lich.break_game_host_port' do
  harness = Module.new do
    source = File.read(File.expand_path('../../lib/lich.rb', __dir__))
    %w[fix_game_host_port break_game_host_port].each do |name|
      method_source = source[/^(?<ind>[ \t]*)def Lich\.#{name}\(gamehost, gameport\)\n.*?^\k<ind>end$/m]
      raise "could not extract Lich.#{name} from lich.rb" unless method_source

      module_eval(method_source.sub("def Lich.#{name}", "def self.#{name}"))
    end
  end
  let(:lich) { harness }

  # GemStone Platinum (gs-plat.simutronics.net:10121, storm.gs4.game.play.net:10124)
  # is shut down, so neither address is rewritten any more.
  it 'leaves the shut-down GemStone Platinum addresses as given' do
    expect(lich.fix_game_host_port('gs-plat.simutronics.net', '10121')).to eq(['gs-plat.simutronics.net', '10121'])
    expect(lich.break_game_host_port('storm.gs4.game.play.net', '10124')).to eq(['storm.gs4.game.play.net', '10124'])
  end

  it 'still rewrites the live GemStone and DragonRealms addresses both ways' do
    {
      ['gs3.simutronics.net', 4900]    => ['storm.gs4.game.play.net', 10_024],
      ['gs4.simutronics.net', 10_321]  => ['storm.gs4.game.play.net', 10_324],
      ['prime.dr.game.play.net', 4901] => ['dr.simutronics.net', 11_024],
    }.each do |legacy, current|
      expect(lich.fix_game_host_port(*legacy)).to eq(current)
      expect(lich.break_game_host_port(*current)).to eq(legacy)
    end
  end
end
