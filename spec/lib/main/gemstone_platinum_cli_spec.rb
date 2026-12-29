# frozen_string_literal: true

require 'rspec'

require_relative '../../login_spec_helper'
require_relative '../../../lib/common/authentication/login_helpers'

# argv_options.rb auto-executes at load time, so (as in argv_options_spec.rb)
# the GameConnection module is lifted out of the shipping source and evaluated
# in a harness. GameConnection runs on every launch, before the --login flow.
RSpec.describe 'Lich::Main::ArgvOptions::GameConnection.handle_gemstone_connection' do
  harness = Module.new do
    source = File.read(File.expand_path('../../../lib/main/argv_options.rb', __dir__))
    body = source[/^(?<ind>[ \t]*)module GameConnection\n(?<body>.*?)^\k<ind>end$/m, :body]
    raise 'could not extract GameConnection from argv_options.rb' unless body

    module_eval(body)
  end
  let(:game_connection) { harness }

  around do |example|
    original_argv = ARGV.dup
    original_frontend = $frontend
    original_platinum = $platinum
    begin
      example.run
    ensure
      ARGV.replace(original_argv)
      $frontend = original_frontend
      $platinum = original_platinum
    end
  end

  before { allow(Lich).to receive(:log) }

  let(:processed_options) { {} }

  def connect(*args)
    ARGV.replace(args)
    game_connection.handle_gemstone_connection(processed_options)
  end

  # GemStone Platinum (storm.gs4.game.play.net:10124) is shut down.
  # init.rb points $stderr at the debug log before this runs, so the reason
  # must go to the STDERR constant to reach the terminal.
  it 'exits 1 with the shut-down reason on the terminal instead of connecting to the Platinum port' do
    message = 'GemStone IV Platinum (GSX) has been shut down, so Lich can no longer log in to it. ' \
              '--platinum selects DragonRealms Platinum (--dragonrealms --platinum). ' \
              'Valid game codes: GS3, GST, GSF, DR, DRX, DRT, DRF'
    debug_log = StringIO.new
    original_stderr = $stderr

    expect {
      $stderr = debug_log
      begin
        expect { connect('--gemstone', '--platinum') }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
      ensure
        $stderr = original_stderr
      end
    }.to output("error: #{message}\n").to_stderr_from_any_process
    expect(debug_log.string).to be_empty
    expect(Lich).to have_received(:log).with("error: #{message}")
    expect(processed_options).to be_empty
  end

  # This path used to check --platinum first and connect to port 10124.
  it 'puts --test ahead of --platinum, as login resolution does' do
    connect('--gemstone', '--test', '--platinum')

    expect(processed_options).to eq(game_host: 'storm.gs4.game.play.net', game_port: 10624)
    expect($platinum).to be(false)
  end

  it 'still connects GemStone Prime' do
    connect('--gemstone', '--stormfront')

    expect(processed_options).to eq(game_host: 'storm.gs4.game.play.net', game_port: 10024)
    expect($frontend).to eq('stormfront')
    expect($platinum).to be(false)
  end

  it 'leaves DragonRealms Platinum on its own port' do
    ARGV.replace(['--dragonrealms', '--platinum'])
    game_connection.handle_dragonrealms_connection(processed_options)

    expect(processed_options).to eq(game_host: 'dr.simutronics.net', game_port: 11124)
    expect($platinum).to be(true)
  end
end

# main.rb runs at load time, so the --login instance check is lifted out of the
# shipping source and evaluated with the locals it reads. It writes to the
# STDERR constant, hence to_stderr_from_any_process.
RSpec.describe 'main.rb --login instance check' do
  source = File.read(File.expand_path('../../../lib/main/main.rb', __dir__))
  check = source[/^(?<ind>[ \t]*)modifiers = ARGV\.dup\n.*?^\k<ind>end\n/m]
  raise 'could not extract the --login instance check from main.rb' unless check

  before { allow(Lich).to receive(:log) }

  def run_check(source, *argv)
    ARGV.replace(argv)
    eval(source, binding, 'main.rb')
  end

  around do |example|
    original_argv = ARGV.dup
    begin
      example.run
    ensure
      ARGV.replace(original_argv)
    end
  end

  it 'exits 1 saying GemStone Platinum is shut down for --gemstone --platinum' do
    expect {
      expect { run_check(check, '--login', 'Platchar', '--gemstone', '--platinum') }
        .to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
    }.to output(/\Aerror: GemStone IV Platinum \(GSX\) has been shut down, so Lich can no longer log in to it\. --platinum selects DragonRealms Platinum/).to_stderr_from_any_process
  end

  it 'keeps the plain invalid-code message for an unknown instance flag' do
    expect {
      expect { run_check(check, '--login', 'Tsetem', '--GS4') }.to raise_error(SystemExit)
    }.to output("error: Invalid game code. Valid game codes: GS3, GST, GSF, DR, DRX, DRT, DRF\n").to_stderr_from_any_process
  end
end

# The launch-data path sets $platinum from the game port. Only GemStone
# Platinum's ports (10121, 10124) ever set it, and that instance is shut down.
RSpec.describe 'main.rb $platinum from launch data' do
  source = File.read(File.expand_path('../../../lib/main/main.rb', __dir__))
  block = source[/^[ \t]*game     = game\.split\('='\)\.last\n(?<block>.*?)^[ \t]*Lich\.log "info: gamehost/m, :block]
  raise 'could not extract the $platinum assignment from main.rb' unless block

  around do |example|
    original_platinum = $platinum
    begin
      example.run
    ensure
      $platinum = original_platinum
    end
  end

  %w[10121 10124 10024 11124].each do |port|
    it "is false for game port #{port}" do
      $platinum = true
      gameport = port # in scope for the eval'd block, which read it while GemStone Platinum ran
      eval(block, binding, 'main.rb')
      expect($platinum).to be(false), "gameport=#{gameport}"
    end
  end
end
