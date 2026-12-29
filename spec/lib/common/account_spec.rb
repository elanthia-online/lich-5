# frozen_string_literal: true

require 'rspec'
require 'json'
require 'open3'
require 'rbconfig'

# Account.members= against the real lib/common/account.rb. Other specs share
# spec/support/account_stub.rb, which is skipped once the real module is
# defined, so the real file is loaded in a child process rather than in this
# one.
RSpec.describe 'Lich::Common::Account.members=' do
  root = File.expand_path('../../..', __dir__)

  # Each C reply is fed to the real Account.members=, and the child prints the
  # resulting members and characters as JSON, one result per reply.
  def members_for(root, replies)
    source = <<~RUBY
      require 'json'
      require './lib/common/authentication/eaccess'
      require './lib/common/account'
      results = JSON.parse(STDIN.read).map do |reply|
        Lich::Common::Account.members = reply
        { 'members' => Lich::Common::Account.members, 'characters' => Lich::Common::Account.characters }
      end
      puts JSON.generate(results)
    RUBY
    out, err, status = Open3.capture3(RbConfig.ruby, "-I#{File.join(root, 'lib')}", '-e', source,
                                      :stdin_data => JSON.generate(replies), :chdir => root)
    raise "child failed (#{status.exitstatus}): #{err}" unless status.success?

    JSON.parse(out)
  end

  it 'stores no members for an empty instance and the pairs for a populated one' do
    replies = [
      "C\t0\t1\t0\t1",
      "C\t0\t100\t0\t1",
      "C\t1\t1\t0\t0\tW_TEST_000\tAlpha",
      "C\t2\t16\t1\t1\tW_TEST_001\tAlpha\tW_TEST_002\tBeta",
      "C\t1\t16\t1\t1\tW_TEST_003\tGamma\n"
    ]
    empty_9_byte, empty_11_byte, one, two, newline_terminated = members_for(root, replies)

    expect(empty_9_byte).to eq('members' => {}, 'characters' => [])
    expect(empty_11_byte).to eq('members' => {}, 'characters' => [])
    expect(one).to eq('members' => { 'W_TEST_000' => 'Alpha' }, 'characters' => ['Alpha'])
    expect(two['characters']).to eq(%w[Alpha Beta])
    expect(newline_terminated['members']).to eq('W_TEST_003' => 'Gamma')
  end
end

# Account.login_game_code (#2553) and the session descriptor's game_code field,
# against the real lib/common/account.rb and lib/common/frontend.rb. As above,
# the real Account is loaded in a child process.
RSpec.describe 'Lich::Common::Account.login_game_code' do
  root = File.expand_path('../../..', __dir__)

  # Runs every case in one child process and returns what it printed for each.
  # @param cases [Array<Hash>] 'game_code' (Account.game_code, or absent) and
  #   'xml_game' (XMLData.game, or absent for no XMLData at all)
  # @return [Array<Hash>] 'login_game_code' and the descriptor's 'descriptor' fields
  def run_cases(root, cases)
    source = <<~RUBY
      require 'json'
      require 'tmpdir'
      module Lich; def self.log(*); end; end
      require './lib/common/authentication/eaccess'
      require './lib/common/account'
      require './lib/common/front-end'
      results = JSON.parse(STDIN.read).map do |kase|
        Object.send(:remove_const, :XMLData) if Object.const_defined?(:XMLData)
        Object.const_set(:XMLData, Struct.new(:game).new(kase['xml_game'])) if kase.key?('xml_game')
        Lich::Common::Account.game_code = kase['game_code']
        Dir.mktmpdir do |dir|
          Lich::Common::Frontend.instance_variable_set(:@tmp_session_dir, dir)
          Lich::Common::Frontend.instance_variable_set(:@session_file, nil)
          path = Lich::Common::Frontend.create_session_file('Sparrow', '127.0.0.1', 1111)
          { 'login_game_code' => Lich::Common::Account.login_game_code, 'descriptor' => JSON.parse(File.read(path)) }
        end
      end
      puts JSON.generate(results)
    RUBY
    out, err, status = Open3.capture3(RbConfig.ruby, '-rbundler/setup', "-I#{File.join(root, 'lib')}", '-e', source,
                                      :stdin_data => JSON.generate(cases), :chdir => root)
    raise "child failed (#{status.exitstatus}): #{err}" unless status.success?

    JSON.parse(out)
  end

  it 'uses the code Lich authenticated with, whatever the game stream says' do
    results = run_cases(root, [
                          { 'game_code' => 'GS3', 'xml_game' => 'GSIV' },
                          { 'game_code' => 'GST', 'xml_game' => 'GST' },
                          { 'game_code' => 'DRX' }
                        ])

    expect(results.map { |result| result['login_game_code'] }).to eq(%w[GS3 GST DRX])
  end

  it 'maps XMLData.game back to the login code when Lich did not authenticate' do
    xml_games = %w[GSIV GST GSF DR DRX DRT DRF]
    results = run_cases(root, xml_games.map { |game| { 'game_code' => nil, 'xml_game' => game } })

    expect(results.map { |result| result['login_game_code'] }).to eq(%w[GS3 GST GSF DR DRX DRT DRF])
  end

  it 'gives the same code for GemStone Prime either way, so one instance never gets two codes' do
    authenticated, from_stream = run_cases(root, [{ 'game_code' => 'GS3', 'xml_game' => 'GSIV' },
                                                  { 'game_code' => nil, 'xml_game' => 'GSIV' }])

    expect(authenticated['login_game_code']).to eq(from_stream['login_game_code'])
  end

  it 'is nil while the game is not known' do
    results = run_cases(root, [
                          { 'game_code' => nil, 'xml_game' => '' },
                          { 'game_code' => nil, 'xml_game' => 'unknown' },
                          { 'game_code' => nil, 'xml_game' => nil },
                          { 'game_code' => '' },
                          { 'game_code' => nil }
                        ])

    expect(results.map { |result| result['login_game_code'] }).to all(be_nil)
  end

  it 'writes the login code into the session descriptor, keeping every other field' do
    authenticated, from_stream, unknown = run_cases(root, [{ 'game_code' => 'GSF' },
                                                           { 'game_code' => nil, 'xml_game' => 'GSIV' },
                                                           { 'game_code' => nil }])

    expect(authenticated['descriptor']).to include('name' => 'Sparrow', 'host' => '127.0.0.1', 'port' => 1111, 'game_code' => 'GSF')
    expect(authenticated['descriptor']['pid']).to be_an(Integer)
    expect(from_stream['descriptor']['game_code']).to eq('GS3')
    expect(unknown['descriptor']).to have_key('game_code')
    expect(unknown['descriptor']['game_code']).to be_nil
  end
end
