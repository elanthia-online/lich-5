# frozen_string_literal: true

require_relative '../../../spec_helper'
require 'ox'
require 'timeout'
require 'common/gameobj'
require 'common/xmlparser'
require 'dragonrealms/commons/common'
require 'dragonrealms/commons/common-items'

# DRCI's gem pouch routines name the worn gem pouch and a worn source
# container by id when the worn-items list (GameObj.inv) shows them (a source
# held in a hand by its hand id first), and send no TIE to a pouch already
# known to be tied off.
#
# The real XMLParser builds the real GameObj from Jazriel's 2026-12-23 stream:
# the worn list (a soft gem pouch, a cloth lootsack, a scuffed traveler's
# pack, the eddy) and a pouch swap, where DR re-sends the hand tag and the
# whole worn list ahead of each reply. Game commands go through the real
# DRC.bput: each send queues that send's lines and get? reads them in order.
RSpec.describe 'DRCI gem pouch fill and tie by id' do
  subject(:drci) { Lich::DragonRealms::DRCI }

  let(:drc) { Lich::DragonRealms::DRC }
  let(:gameobj) { Lich::Common::GameObj }
  let(:parser) { Lich::Common::XMLParser.new }
  let(:buffer) { [] }
  let(:sent) { [] }

  pouch_id = '107578306'
  lootsack_id = '107250646'
  pack_id = '107250688'
  prompt = '<prompt time="1797999576">&gt;</prompt>'
  pouch_line = %(  a <a exist="#{pouch_id}" noun="pouch">soft gem pouch</a>)
  others = [
    %(  a <a exist="#{lootsack_id}" noun="lootsack">heavy Imperial weave cloth lootsack</a>),
    '  a <a exist="107250763" noun="eddy">swirling eddy of incandescent light bound by a gold-striated coralite frame</a>',
    '  a <a exist="107250747" noun="bag">heavy silk duffel bag</a>',
    %(  a <a exist="#{pack_id}" noun="pack">scuffed traveler's pack</a>),
    '  a <a exist="107250645" noun="bucket">portable silversteel bucket with a flared rim</a>'
  ].freeze

  filled = 'You open your soft gem pouch and quickly fill it with 4 gems from your cloth lootsack, closing it quickly.'
  no_gems = "There aren't any gems in the cloth lootsack."
  already_tied = 'The soft gem pouch has already been tied off.'
  tied = 'You tie up the soft gem pouch.'
  empty_tie = "Tie it off when it's empty?  Why?"
  needs_tie = "You'd better tie it up before putting any more gems in it."
  too_full = 'You think the soft gem pouch is too full to fit another gem into.'
  # From a 2026-12 log: the FILL needs-tie wording, "You'll need" mid-line.
  too_valuable = "The soft gem pouch is too valuable to leave untied.  You'll need to tie it up before putting more gems inside."

  def feed(*lines)
    lines.flatten.each { |l| Ox.sax_parse(parser, l, convert_special: false, symbolize: false, skip: :skip_none) }
  end

  def worn_list(*items)
    [list_start_line, *items, '<popStream/>']
  end

  def list_start_line
    "<clearStream id='inv' ifClosed=''/><pushStream id='inv'/>Your worn items are:"
  end

  # Each send queues its lines; lines carrying XML go through the parser as
  # they are read, as the game thread would have parsed them before bput saw
  # the text.
  def game(*lines_per_send)
    allow(drc).to receive(:waitrt?)
    allow(drc).to receive(:clear) { buffer.clear }
    allow(drc).to receive(:put) do |message|
      sent << message
      lines = Array(lines_per_send[sent.size - 1])
      raise "unexpected send: #{message}" if sent.size > lines_per_send.size

      lines.each do |line|
        feed(line) if line.include?('<')
        buffer << line.gsub(/<[^>]*>/, '')
      end
    end
    allow(drc).to receive(:get?) { buffer.shift }
    allow(drc).to receive(:pause) { sleep(0.001) }
  end

  before do
    allow(XMLData).to receive(:game).and_return('DR')
    parser.instance_variable_set(:@game, 'DR')
    allow(Flags).to receive(:matchers).and_call_original
    allow(Flags).to receive(:flags).and_call_original
    gameobj.clear_inv
    gameobj.new_right_hand(nil, nil, 'Empty')
    gameobj.new_left_hand(nil, nil, 'Empty')
    drci.clear_tied_gem_pouches
    game
  end

  after do
    drci.clear_tied_gem_pouches
    gameobj.clear_inv
  end

  describe '.fill_gem_pouch_with_container' do
    context 'with the pouch and the lootsack in the worn list' do
      before { feed(worn_list(*others[0, 1], pouch_line, *others[1..])) }

      it 'fills the pouch by id from the lootsack by id' do
        game([filled, prompt])
        drci.fill_gem_pouch_with_container('soft', 'pouch', 'lootsack')
        expect(sent).to eq(["fill ##{pouch_id} with ##{lootsack_id}"])
      end

      it "looks up an adj.noun source (traveler's.pack) by its words" do
        game([filled, prompt])
        drci.fill_gem_pouch_with_container('soft', 'pouch', "traveler's.pack")
        expect(sent).to eq(["fill ##{pouch_id} with ##{pack_id}"])
      end

      it 'keeps a source no worn item is by its name (the eddy is noun eddy, not portal)' do
        game([filled, prompt])
        drci.fill_gem_pouch_with_container('soft', 'pouch', 'portal')
        expect(sent).to eq(["fill ##{pouch_id} with my portal"])
      end

      it 'passes "#<id>" and "my ..." sources through unchanged' do
        game([filled, prompt], [filled, prompt])
        drci.fill_gem_pouch_with_container('soft', 'pouch', '#107619469')
        drci.fill_gem_pouch_with_container('soft', 'pouch', 'my cloth lootsack')
        expect(sent).to eq(["fill ##{pouch_id} with #107619469", "fill ##{pouch_id} with my cloth lootsack"])
      end

      it 'ignores a soft gem pouch in a hand: the worn one is filled' do
        gameobj.new_left_hand('555', 'pouch', 'soft gem pouch')
        game([filled, prompt])
        drci.fill_gem_pouch_with_container('soft', 'pouch', 'lootsack')
        expect(sent).to eq(["fill ##{pouch_id} with ##{lootsack_id}"])
      end

      it 'matches a two-word adjective ("soft gem")' do
        game([filled, prompt])
        drci.fill_gem_pouch_with_container('soft gem', 'pouch', 'lootsack')
        expect(sent).to eq(["fill ##{pouch_id} with ##{lootsack_id}"])
      end

      it 'falls back to the name for an adjective that is not in the worn name' do
        game([filled, prompt])
        drci.fill_gem_pouch_with_container('black', 'pouch', 'lootsack')
        expect(sent).to eq(["fill my black pouch with ##{lootsack_id}"])
      end

      it 'ties the pouch by id after a fill that moved gems, then never again once it is known tied' do
        game([filled, prompt], [already_tied, prompt], [filled, prompt], [filled, prompt])
        3.times { drci.fill_gem_pouch_with_container('soft', 'pouch', 'lootsack', nil, nil, true) }
        expect(sent).to eq([
                             "fill ##{pouch_id} with ##{lootsack_id}",
                             "tie ##{pouch_id} ",
                             "fill ##{pouch_id} with ##{lootsack_id}",
                             "fill ##{pouch_id} with ##{lootsack_id}"
                           ])
      end

      it 'remembers a pouch it tied itself ("You tie up ...")' do
        game([filled, prompt], [tied, prompt], [filled, prompt])
        2.times { drci.fill_gem_pouch_with_container('soft', 'pouch', 'lootsack', nil, nil, true) }
        expect(sent.grep(/^tie/)).to eq(["tie ##{pouch_id} "])
      end

      # pick asks for tying on its first fill only, so a first box with no
      # gems must still tie an untied pouch that already holds gems; else the
      # pouch reaches "You'd better tie it up" at 70 gems with tying off, and
      # that means swap.
      it 'ties an untied pouch after a fill that found no gems' do
        game([no_gems, prompt], [tied, prompt])
        drci.fill_gem_pouch_with_container('soft', 'pouch', 'lootsack', nil, nil, true)
        expect(sent).to eq(["fill ##{pouch_id} with ##{lootsack_id}", "tie ##{pouch_id} "])
      end

      it 'sends no TIE after a fill that found no gems once the pouch is known tied' do
        drci.send(:note_gem_pouch_tied, "##{pouch_id}")
        game([no_gems, prompt])
        drci.fill_gem_pouch_with_container('soft', 'pouch', 'lootsack', nil, nil, true)
        expect(sent).to eq(["fill ##{pouch_id} with ##{lootsack_id}"])
      end

      it 'fills from a box in hand by its hand id (pick)' do
        gameobj.new_right_hand('900', 'strongbox', 'iron strongbox')
        game([filled, prompt])
        drci.fill_gem_pouch_with_container('soft', 'pouch', 'strongbox')
        expect(sent).to eq(["fill ##{pouch_id} with #900"])
      end

      it 'ties again next time after an empty-pouch reply (nothing was tied)' do
        game([filled, prompt], [empty_tie, prompt], [filled, prompt], [already_tied, prompt])
        2.times { drci.fill_gem_pouch_with_container('soft', 'pouch', 'lootsack', nil, nil, true) }
        expect(sent.grep(/^tie/)).to eq(["tie ##{pouch_id} ", "tie ##{pouch_id} "])
      end

      it 'ties again next time after a failed tie' do
        game([filled, prompt], ['Tie what?', prompt], [filled, prompt], [already_tied, prompt])
        2.times { drci.fill_gem_pouch_with_container('soft', 'pouch', 'lootsack', nil, nil, true) }
        expect(sent.grep(/^tie/).size).to eq(2)
      end

      it 'sends no TIE when tying is off' do
        game([filled, prompt])
        drci.fill_gem_pouch_with_container('soft', 'pouch', 'lootsack')
        expect(sent.grep(/^tie/)).to be_empty
      end

      it 'still ties when the game says the pouch needs it, even if it was recorded tied' do
        drci.send(:note_gem_pouch_tied, "##{pouch_id}")
        game([needs_tie, prompt], [already_tied, prompt], [filled, prompt])
        drci.fill_gem_pouch_with_container('soft', 'pouch', 'lootsack', nil, nil, true)
        expect(sent).to eq([
                             "fill ##{pouch_id} with ##{lootsack_id}",
                             "tie ##{pouch_id} ",
                             "fill ##{pouch_id} with ##{lootsack_id}"
                           ])
      end

      it 'ties and fills again after "too valuable to leave untied" (no bput timeout)' do
        game([too_valuable, prompt], [tied, prompt], [filled, prompt])
        started = Time.now
        drci.fill_gem_pouch_with_container('soft', 'pouch', 'lootsack', nil, nil, true)
        expect(Time.now - started).to be < 5
        expect(sent).to eq([
                             "fill ##{pouch_id} with ##{lootsack_id}",
                             "tie ##{pouch_id} ",
                             "fill ##{pouch_id} with ##{lootsack_id}"
                           ])
      end

      it 'swaps the pouch after "too valuable to leave untied" when tying is off' do
        expect(drci).to receive(:swap_out_full_gempouch?)
          .with('soft', 'pouch', nil, 'rucksack', false).and_return(true)
        game([too_valuable, prompt], [filled, prompt])
        drci.fill_gem_pouch_with_container('soft', 'pouch', 'lootsack', nil, 'rucksack', false)
        expect(sent.grep(/^fill/).size).to eq(2)
      end

      it 'is not fooled by another player quoting the line, and reads the real reply after it' do
        quoted = %(Someone says, "#{too_valuable}")
        game([quoted, filled, prompt])
        drci.fill_gem_pouch_with_container('soft', 'pouch', 'lootsack', nil, nil, false)
        expect(sent).to eq(["fill ##{pouch_id} with ##{lootsack_id}"])
      end

      it 'stops after the retry limit when every fill says the pouch needs tying and every tie works' do
        game(*Array.new(20) { |i| i.even? ? [needs_tie, prompt] : [already_tied, prompt] })
        drci.fill_gem_pouch_with_container('soft', 'pouch', 'lootsack', nil, nil, true, retries: 3)
        expect(sent.grep(/^fill/).size).to eq(3)
      end
    end

    # taskmaster's sort_sack fills from 'sack' while it holds the reward sack;
    # a sack the character also wears must not be filled from instead.
    context 'with a sack worn and the source named "sack"' do
      before { feed(worn_list(pouch_line, '  a <a exist="555" noun="sack">coarse burlap sack</a>', *others)) }

      it 'fills from the sack in hand by its hand id, not the worn one' do
        gameobj.new_right_hand('888', 'sack', 'woven sack')
        game([filled, prompt])
        drci.fill_gem_pouch_with_container('soft', 'pouch', 'sack')
        expect(sent).to eq(["fill ##{pouch_id} with #888"])
      end

      it 'keeps the name when both hands hold a sack (the game picks, as before)' do
        gameobj.new_right_hand('888', 'sack', 'woven sack')
        gameobj.new_left_hand('889', 'sack', 'woven sack')
        game([filled, prompt])
        drci.fill_gem_pouch_with_container('soft', 'pouch', 'sack')
        expect(sent).to eq(["fill ##{pouch_id} with my sack"])
      end

      it 'fills from the worn sack by id when no sack is in hand' do
        gameobj.new_right_hand('900', 'strongbox', 'iron strongbox')
        game([filled, prompt])
        drci.fill_gem_pouch_with_container('soft', 'pouch', 'sack')
        expect(sent).to eq(["fill ##{pouch_id} with #555"])
      end
    end

    context 'with no worn list' do
      it 'sends the old commands, and an already-tied reply for a name is not remembered' do
        game([filled, prompt], [already_tied, prompt], [filled, prompt], [already_tied, prompt])
        2.times { drci.fill_gem_pouch_with_container('soft', 'pouch', 'lootsack', nil, nil, true) }
        expect(sent).to eq([
                             'fill my soft pouch with my lootsack',
                             'tie my soft pouch ',
                             'fill my soft pouch with my lootsack',
                             'tie my soft pouch '
                           ])
      end
    end

    context 'with two worn pouches matching the adjective' do
      it 'picks the one with "gem" in its name' do
        feed(worn_list('  a <a exist="777" noun="pouch">soft leather pouch</a>', pouch_line, *others))
        game([filled, prompt])
        drci.fill_gem_pouch_with_container('soft', 'pouch', 'lootsack')
        expect(sent).to eq(["fill ##{pouch_id} with ##{lootsack_id}"])
      end

      it 'falls back to the name when both are gem pouches (the game picks, as before)' do
        feed(worn_list('  a <a exist="777" noun="pouch">soft gem pouch</a>', pouch_line, *others))
        game([filled, prompt])
        drci.fill_gem_pouch_with_container('soft', 'pouch', 'lootsack')
        expect(sent).to eq(["fill my soft pouch with ##{lootsack_id}"])
      end
    end

    context 'when the pouch fills up and is swapped for one from the spare container' do
      new_pouch_id = '107600000'
      list_without_pouch = ["<clearStream id='inv' ifClosed=''/><pushStream id='inv'/>Your worn items are:", *others, '<popStream/>']
      list_with_new = ["<clearStream id='inv' ifClosed=''/><pushStream id='inv'/>Your worn items are:",
                       %(  a <a exist="#{new_pouch_id}" noun="pouch">soft gem pouch</a>), *others, '<popStream/>']

      before do
        feed(worn_list(pouch_line, *others))
        # No other pouch on the belt.
        allow(Lich::Util).to receive(:issue_command).and_return(['All of your items worn attached to the belt:', '  nothing'])
      end

      it 'removes and stores the full pouch by id, wears the new one by id, and fills the new one' do
        game(
          [too_full, prompt],
          [%(<left exist="#{pouch_id}" noun="pouch">soft gem pouch</left>#{list_without_pouch.first}), *list_without_pouch[1..],
           %(You remove a <a exist="#{pouch_id}" noun="pouch">soft gem pouch</a> from your belt.), prompt],
          ['<left>Empty</left>', %(You put your <a exist="#{pouch_id}" noun="pouch">pouch</a> in the <a exist="-44094" noun="eddy">swirling eddy</a>.), prompt],
          [%(<left exist="#{new_pouch_id}" noun="pouch">soft gem pouch</left>),
           %(You get a <a exist="#{new_pouch_id}" noun="pouch">soft gem pouch</a> from inside your <a exist="107250748" noun="quiver">thigh quiver</a>.), prompt],
          [%(<left>Empty</left>#{list_with_new.first}), *list_with_new[1..],
           %(You attach a <a exist="#{new_pouch_id}" noun="pouch">soft gem pouch</a> to your belt.), prompt],
          [empty_tie, prompt],
          [filled, prompt],
          [tied, prompt]
        )
        drci.fill_gem_pouch_with_container('soft', 'pouch', 'lootsack', 'portal', 'quiver', true)
        expect(sent).to eq([
                             "fill ##{pouch_id} with ##{lootsack_id}",
                             "remove ##{pouch_id}",
                             "put ##{pouch_id} in my portal",
                             'get my soft pouch from my quiver',
                             "wear ##{new_pouch_id}",
                             "tie ##{new_pouch_id} ",
                             "fill ##{new_pouch_id} with ##{lootsack_id}",
                             "tie ##{new_pouch_id} "
                           ])
      end
    end
  end

  describe '.swap_out_full_gempouch? with a spare on the belt' do
    spare_id = '108000001'

    it 'unties the belt spare by id, never the pouch it just removed' do
      feed(worn_list(pouch_line, %(  a <a exist="#{spare_id}" noun="pouch">soft gem pouch</a>), *others))
      allow(Lich::Util).to receive(:issue_command)
        .and_return(['All of your items worn attached to the belt:', '  a soft gem pouch'])
      after_remove = ["<clearStream id='inv' ifClosed=''/><pushStream id='inv'/>Your worn items are:",
                      %(  a <a exist="#{spare_id}" noun="pouch">soft gem pouch</a>), *others, '<popStream/>']
      # Two soft gem pouches are worn, so the full one goes by name, as the
      # game picks it; the REMOVE's worn list, ahead of its reply, shows only
      # the spare.
      game(
        ['<left exist="107578306" noun="pouch">soft gem pouch</left>' + after_remove.first, *after_remove[1..],
         'You remove a soft gem pouch from your belt.', prompt],
        ['<left>Empty</left>', "You put your pouch in your traveler's pack.", prompt],
        [%(<left exist="#{spare_id}" noun="pouch">soft gem pouch</left>), 'You untie a soft gem pouch from your belt.', prompt],
        ['<left>Empty</left>', 'You attach a soft gem pouch to your belt.', prompt]
      )
      expect(drci.swap_out_full_gempouch?('soft', 'pouch', "traveler's pack")).to be true
      expect(sent).to eq([
                           'remove my soft pouch',
                           "put my soft pouch in my traveler's pack",
                           "untie ##{spare_id} ",
                           "wear ##{spare_id}"
                         ])
    end
  end

  describe '.swap_out_full_gempouch? when the worn list lags the REMOVE' do
    it 'never unties or wears the pouch it just removed, even while the list still shows it worn' do
      feed(worn_list(pouch_line, *others))
      allow(Lich::Util).to receive(:issue_command)
        .and_return(['All of your items worn attached to the belt:', '  a soft gem pouch'])
      # No worn list with these replies: GameObj.inv still shows the full pouch.
      game(
        ['You remove a soft gem pouch from your belt.', prompt],
        ["You put your pouch in your traveler's pack.", prompt],
        ['You untie a soft gem pouch from your belt.', prompt],
        ['You attach a soft gem pouch to your belt.', prompt]
      )
      expect(drci.swap_out_full_gempouch?('soft', 'pouch', "traveler's pack")).to be true
      expect(sent).to eq([
                           "remove ##{pouch_id}",
                           "put ##{pouch_id} in my traveler's pack",
                           'untie my soft pouch ',
                           'wear my soft pouch'
                         ])
    end
  end

  describe '.swap_out_full_gempouch? when the hand tag lags the PUT' do
    it 'wears the spare it got by id, not the removed pouch the left hand still shows' do
      spare = '108000002'
      feed(worn_list(pouch_line, *others))
      allow(Lich::Util).to receive(:issue_command).and_return(['All of your items worn attached to the belt:'])
      game(
        [%(<left exist="#{pouch_id}" noun="pouch">soft gem pouch</left>), 'You remove a soft gem pouch from your belt.', prompt],
        # No <left>Empty</left>: the left hand still reads as the full pouch.
        ["You put your pouch in your traveler's pack.", prompt],
        [%(<right exist="#{spare}" noun="pouch">soft gem pouch</right>), 'You get a soft gem pouch from inside your thigh quiver.', prompt],
        # The game's WEAR: hand tag and worn list first, then the reply.
        ['<right>Empty</right>', *worn_list(%(  a <a exist="#{spare}" noun="pouch">soft gem pouch</a>), *others),
         'You attach a soft gem pouch to your belt.', prompt]
      )
      allow(drci).to receive(:put_away_item?).and_wrap_original do |original, *args|
        original.call(*args)
        true
      end
      expect(drci.swap_out_full_gempouch?('soft', 'pouch', "traveler's pack", 'quiver')).to be true
      expect(sent.last).to eq("wear ##{spare}")
    end
  end

  describe '.tie_gem_pouch (deprecated)' do
    it 'ties the worn pouch by id and remembers it tied' do
      feed(worn_list(pouch_line, *others))
      game([already_tied, prompt])
      drci.tie_gem_pouch('soft', 'pouch')
      expect(sent).to eq(["tie ##{pouch_id} "])
      expect(drci.send(:gem_pouch_tied?, "##{pouch_id}")).to be true
    end
  end

  # A WEAR that returned early (its bput matched "You manage to remain
  # upright!") left "You attach a soft gem pouch to your belt." for the TIE
  # after it. Read as the TIE's success, the empty pouch was remembered as
  # tied, so no later fill tied it (2026-12 log).
  describe 'a WEAR reply left over for the TIE of a new pouch' do
    wear_reply = 'You attach a soft gem pouch to your belt.'

    it 'does not remember the pouch tied, so the next fill with tying on ties it' do
      feed(worn_list(pouch_line, *others))
      game([wear_reply, empty_tie, prompt], [filled, prompt], [tied, prompt])
      Timeout.timeout(5) do
        expect(drci.tie_gem_pouch?('soft', 'pouch')).to be false
        expect(drci.send(:gem_pouch_tied?, "##{pouch_id}")).to be false
        drci.fill_gem_pouch_with_container('soft', 'pouch', 'lootsack', nil, nil, true)
      end
      expect(sent).to eq([
                           "tie ##{pouch_id} ",
                           "fill ##{pouch_id} with ##{lootsack_id}",
                           "tie ##{pouch_id} "
                         ])
      expect(drci.send(:gem_pouch_tied?, "##{pouch_id}")).to be true
    end
  end

  describe 'the tied-pouch memory' do
    it 'keeps at most TIED_GEM_POUCH_IDS_MAX ids, dropping the oldest' do
      max = drci::TIED_GEM_POUCH_IDS_MAX
      Timeout.timeout(5) { (max + 1).times { |i| drci.send(:note_gem_pouch_tied, "##{1000 + i}") } }
      expect(drci.send(:gem_pouch_tied?, '#1000')).to be false
      expect(drci.send(:gem_pouch_tied?, "##{1000 + max}")).to be true
    end

    it 'never records a name or junk' do
      ['soft pouch', 'my soft pouch', '', nil, '#', '#12a'].each { |ref| drci.send(:note_gem_pouch_tied, ref) }
      expect(drci.send(:gem_pouch_tied?, 'soft pouch')).to be false
      expect(drci.instance_variable_get(:@tied_gem_pouch_ids)).to eq([])
    end

    it 'is safe to record from two threads at once' do
      threads = Array.new(4) { |t| Thread.new { 50.times { |i| drci.send(:note_gem_pouch_tied, "##{(t * 100) + i}") } } }
      begin
        Timeout.timeout(5) { threads.each(&:join) }
      ensure
        threads.each(&:kill)
      end
      expect(drci.instance_variable_get(:@tied_gem_pouch_ids).size).to eq(drci::TIED_GEM_POUCH_IDS_MAX)
    end
  end
end
