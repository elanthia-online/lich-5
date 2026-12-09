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
