# frozen_string_literal: true

require_relative '../../../spec_helper'
require 'common/gameobj'
require 'gemstone/group'
require 'gemstone/overwatch'
require 'gemstone/infomon/xmlparser'

# The game puts the IconJOINED tag on the first line a JOIN produces. That is
# usually "You join X." itself, but a JOIN that also wakes or reveals you puts it
# on that message, leaving the join line with nothing else marking it as group text.
RSpec.describe Lich::Gemstone::Infomon::XMLParser, 'joining a group' do
  let(:group) { Lich::Gemstone::Group }
  let(:game_obj) { Lich::Common::GameObj }
  let(:join_line) { %(You join <a exist="-1234567" noun="Examplechar">Examplechar</a>.\r\n) }

  around do |example|
    saved = %i[@@members @@leader @@checked @@status].to_h { |key| [key, group.class_variable_get(key)] }
    example.run
  ensure
    saved.each { |key, value| group.class_variable_set(key, value) }
  end

  before do
    game_obj.clear_pcs
    game_obj.new_pc('-1234567', 'Examplechar', 'Examplechar')
    group.refresh
    group.leader = :self
    group.checked = true
  end

  after { game_obj.clear_pcs }

  def expect_joined
    expect(group._members.map(&:noun)).to eq(['Examplechar'])
    expect(group.leader.noun).to eq('Examplechar')
    expect(group.checked?).to be(false)
  end

  it 'records the leader when the IconJOINED tag shares the join line' do
    described_class.parse("<indicator id='IconJOINED' visible='y'/>#{join_line}")
    expect_joined
  end

  it 'records the leader when the JOIN woke you and the tag is on that line' do
    described_class.parse("<indicator id='IconJOINED' visible='y'/>You wake up from your sleep.\r\n")
    described_class.parse(join_line)
    expect_joined
  end

  it 'records the leader when the JOIN revealed you and the tag is on that line' do
    described_class.parse("<indicator id='IconHIDDEN' visible='n'/><indicator id='IconJOINED' visible='y'/>You come out of hiding.\r\n")
    described_class.parse(join_line)
    expect_joined
  end
end
