# frozen_string_literal: true

require_relative '../../spec_helper'
require 'tmpdir'
require 'rexml/document'
require_relative '../../../lib/common/gameobj'

RSpec.describe Lich::Common::GameObj do
  before do
    # NOTE: class_variable_set used because GameObj is a production class with no reset! method
    %i[@@loot @@npcs @@npc_status @@pcs @@pc_status @@inv @@room_desc
       @@fam_loot @@fam_npcs @@fam_pcs @@fam_room_desc @@index @@type_cache @@contents].each do |cv|
      described_class.class_variable_get(cv).clear if described_class.class_variable_defined?(cv)
    end
    described_class.class_variable_set(:@@right_hand, nil)
    described_class.class_variable_set(:@@left_hand, nil)
    described_class.class_variable_set(:@@reserve, nil)

    described_class.new_right_hand('r1', 'empty', 'Empty')
    described_class.new_left_hand('l1', 'empty', 'Empty')

    XMLData.singleton_class.class_eval do
      attr_accessor :current_target_ids, :current_target_id
    end
    XMLData.current_target_ids = []
    XMLData.current_target_id = nil

    allow(described_class).to receive(:respond)
    allow(described_class).to receive(:echo)
    allow(Lich).to receive(:log)
  end

  describe '.new_inv' do
    let(:item_id) { '12345' }
    let(:item_noun) { 'pouch' }
    let(:item_name) { 'red gem pouch' }
    let(:container_id) { '67890' }
    let(:before_name) { 'get #12345 in #67890' }
    let(:after_name) { nil }

    context 'when container is nil (item not in a container)' do
      it 'adds the item to @@inv' do
        obj = described_class.new_inv(item_id, item_noun, item_name)

        expect(described_class.inv).to include(obj)
        expect(obj.id).to eq(item_id)
        expect(obj.noun).to eq(item_noun)
        expect(obj.name).to eq(item_name)
      end

      it 'does not add to @@contents' do
        described_class.new_inv(item_id, item_noun, item_name)

        expect(described_class.containers).to be_empty
      end
    end

    context 'when container is specified' do
      it 'adds the item to the container in @@contents' do
        obj = described_class.new_inv(item_id, item_noun, item_name, container_id)

        containers = described_class.containers
        expect(containers).to have_key(container_id)
        expect(containers[container_id]).to include(obj)
      end

      it 'does not add to @@inv' do
        described_class.new_inv(item_id, item_noun, item_name, container_id)

        expect(described_class.inv).to be_nil
      end

      it 'initializes the container array if it does not exist' do
        # This is the bug fix test - previously this would fail silently
        # because @@contents[container_id] was nil and nil.push() did nothing
        obj = described_class.new_inv(item_id, item_noun, item_name, container_id)

        containers = described_class.containers
        expect(containers[container_id]).to be_an(Array)
        expect(containers[container_id]).to contain_exactly(obj)
      end

      it 'appends to existing container array' do
        first_obj = described_class.new_inv('111', 'gem', 'ruby', container_id)
        second_obj = described_class.new_inv('222', 'gem', 'sapphire', container_id)

        containers = described_class.containers
        expect(containers[container_id]).to contain_exactly(first_obj, second_obj)
      end

      it 'stores items in separate containers correctly' do
        container_a = 'container_a'
        container_b = 'container_b'

        obj_a = described_class.new_inv('111', 'gem', 'ruby', container_a)
        obj_b = described_class.new_inv('222', 'gem', 'sapphire', container_b)

        containers = described_class.containers
        expect(containers[container_a]).to contain_exactly(obj_a)
        expect(containers[container_b]).to contain_exactly(obj_b)
      end
    end

    context 'with before_name and after_name' do
      it 'stores before_name on the object' do
        obj = described_class.new_inv(item_id, item_noun, item_name, container_id, before_name)

        expect(obj.before_name).to eq(before_name)
      end

      it 'stores after_name on the object' do
        obj = described_class.new_inv(item_id, item_noun, item_name, container_id, before_name, 'after text')

        expect(obj.after_name).to eq('after text')
      end

      it 'refreshes before_name on a name-preserving move to a new container' do
        # Same id/noun/name -> same identity-index entry, so the instance is
        # reused. A move must update its command metadata, not keep the stale one.
        first  = described_class.new_inv('10', 'gem', 'ruby', '20', 'get #10 in #20')
        second = described_class.new_inv('10', 'gem', 'ruby', '30', 'get #10 in #30')

        expect(second).to equal(first) # reused instance
        expect(second.before_name).to eq('get #10 in #30')
      end

      it 'does not let a nil observation blank a known before_name' do
        obj = described_class.new_inv('11', 'gem', 'opal', '20', 'get #11 in #20')
        described_class.new_inv('11', 'gem', 'opal', '20', nil) # e.g. a source with no command

        expect(obj.before_name).to eq('get #11 in #20')
      end
    end

    context 'with integer id' do
      it 'converts integer id to string' do
        obj = described_class.new_inv(12345, item_noun, item_name)

        expect(obj.id).to eq('12345')
      end
    end
  end

  describe '.containers' do
    it 'returns a duplicate of @@contents' do
      described_class.new_inv('123', 'gem', 'ruby', 'container1')

      containers = described_class.containers
      containers['container1'] = []

      # Original should not be affected
      expect(described_class.containers['container1']).not_to be_empty
    end

    it 'returns duplicated inner arrays so a reader iterating one is unaffected by in-place mutation' do
      described_class.new_inv('10', 'gem', 'ruby', 'container1')
      described_class.new_inv('11', 'gem', 'opal', 'container1')
      described_class.new_inv('12', 'gem', 'jade', 'container1')

      snapshot = described_class.containers['container1']
      visited = []
      snapshot.each do |item|
        visited << item.id
        # Simulate a hand pickup reconciling the live model mid-iteration: this
        # reject!s the live inner array. A shared inner array would shift the
        # iterator and silently skip '11'.
        described_class.remove_inv_item('11') if item.id == '10'
      end

      expect(visited).to eq(%w[10 11 12])
    end
  end

  describe '.upsert_inv' do
    it 'adds a new item like new_inv when nothing pre-exists' do
      described_class.upsert_inv('123', 'gem', 'ruby', 'container1')

      expect(described_class.containers['container1'].map(&:id)).to eq(['123'])
    end

    it 'refreshes an item in place without duplicating it' do
      described_class.new_inv('123', 'gem', 'ruby', 'container1')
      described_class.upsert_inv('123', 'gem', 'ruby', 'container1')

      expect(described_class.containers['container1'].count { |o| o.id == '123' }).to eq(1)
    end

    it 'moves an item to its new container, leaving no stale copy' do
      described_class.new_inv('123', 'gem', 'ruby', 'container1')
      described_class.new_inv('999', 'gem', 'opal', 'container1') # bystander stays

      described_class.upsert_inv('123', 'gem', 'ruby', 'container2')

      expect(described_class.containers['container1'].map(&:id)).to eq(['999'])
      expect(described_class.containers['container2'].map(&:id)).to eq(['123'])
    end

    it 'removes a prior copy even when the name changed (e.g. gained "(closed)")' do
      described_class.new_inv('123', nil, 'soft gem pouch', 'container1')
      described_class.upsert_inv('123', nil, 'soft gem pouch (closed)', 'container1')

      list = described_class.containers['container1']
      expect(list.map(&:id)).to eq(['123'])
      expect(list.first.name).to eq('soft gem pouch (closed)')
    end

    it 'evicts the orphaned index entry for the old name immediately (no wait for TTL prune)' do
      index = described_class.class_variable_get(:@@index)
      described_class.new_inv('123', nil, 'soft gem pouch', 'container1')
      expect(index).to have_key('123||soft gem pouch') # noun is nil -> empty segment

      described_class.upsert_inv('123', nil, 'soft gem pouch (closed)', 'container1')

      # The renamed entry is live; the old-name entry is a dead orphan and must be
      # gone right away rather than lingering until the next prune sweep.
      expect(index).to have_key('123||soft gem pouch (closed)')
      expect(index).not_to have_key('123||soft gem pouch')
    end

    it 'keeps a same-id variant that is still live in another registry' do
      index = described_class.class_variable_get(:@@index)
      described_class.new_right_hand('123', 'pouch', 'a soft gem pouch') # live in a hand
      described_class.new_inv('123', 'pouch', 'a soft gem pouch', 'container1')

      described_class.upsert_inv('123', 'pouch', 'a soft gem pouch (closed)', 'container1')

      # The hand variant shares the id but is a distinct, still-held instance;
      # eviction is by object identity, so it must survive.
      expect(index).to have_key('123|pouch|a soft gem pouch') # held in the hand
      expect(index).to have_key('123|pouch|a soft gem pouch (closed)')
    end

    it 'relocates a contained item to worn inv when container is nil' do
      described_class.new_inv('123', 'gem', 'ruby', 'container1')

      described_class.upsert_inv('123', 'gem', 'ruby', nil)

      expect(described_class.containers['container1'].map(&:id)).to eq([])
      expect(described_class.inv.map(&:id)).to eq(['123'])
    end

    it 'converts an integer id to string' do
      obj = described_class.upsert_inv(12345, 'gem', 'ruby')

      expect(obj.id).to eq('12345')
    end
  end

  describe '.remove_inv_item' do
    it 'removes the id from a container' do
      described_class.new_inv('123', 'gem', 'ruby', 'container1')
      described_class.new_inv('999', 'gem', 'opal', 'container1') # bystander stays

      described_class.remove_inv_item('123')

      expect(described_class.containers['container1'].map(&:id)).to eq(['999'])
    end

    it 'removes the id from worn inv' do
      described_class.new_inv('123', 'gem', 'ruby')

      described_class.remove_inv_item('123')

      expect(described_class.inv.to_a.map(&:id)).to eq([])
    end

    it 'removes every placement across containers' do
      described_class.new_inv('123', 'gem', 'ruby', 'container1')
      described_class.new_inv('123', 'gem', 'ruby', 'container2') # stale duplicate elsewhere

      described_class.remove_inv_item('123')

      expect(described_class.containers['container1'].map(&:id)).to eq([])
      expect(described_class.containers['container2'].map(&:id)).to eq([])
    end

    it 'is a no-op for an unknown id' do
      described_class.new_inv('999', 'gem', 'opal', 'container1')

      described_class.remove_inv_item('123')

      expect(described_class.containers['container1'].map(&:id)).to eq(['999'])
    end

    it 'is a no-op for nil' do
      described_class.new_inv('999', 'gem', 'opal', 'container1')

      expect { described_class.remove_inv_item(nil) }.not_to raise_error
      expect(described_class.containers['container1'].map(&:id)).to eq(['999'])
    end

    # Adversarial: empty hands fire remove_inv_item(nil) constantly. The nil
    # guard must not let that match and wipe a nil-id entry (obj.id == nil).
    it 'does NOT remove a nil-id entry when called with nil' do
      described_class.new_inv(nil, 'thing', 'a mysterious idless thing', 'container1')

      described_class.remove_inv_item(nil)

      expect(described_class.containers['container1'].map(&:name)).to eq(['a mysterious idless thing'])
    end

    it 'is a no-op for an empty-string id' do
      described_class.new_inv('999', 'gem', 'opal', 'container1')

      described_class.remove_inv_item('')

      expect(described_class.containers['container1'].map(&:id)).to eq(['999'])
    end

    it 'accepts an integer id' do
      described_class.new_inv('123', 'gem', 'ruby', 'container1')

      described_class.remove_inv_item(123)

      expect(described_class.containers['container1'].map(&:id)).to eq([])
    end
  end

  describe '.clear_inv' do
    it 'clears the @@inv array' do
      described_class.new_inv('123', 'gem', 'ruby')
      expect(described_class.inv).not_to be_nil

      described_class.clear_inv
      expect(described_class.inv).to be_nil
    end

    it 'does not clear @@contents' do
      described_class.new_inv('123', 'gem', 'ruby', 'container1')

      described_class.clear_inv

      expect(described_class.containers).to have_key('container1')
    end
  end

  describe '.new_reserve' do
    let(:item_id)   { '279838' }
    let(:item_noun) { 'lilac' }
    let(:item_name) { 'sprig of wild lilac' }

    it 'adds the item to @@reserve' do
      obj = described_class.new_reserve(item_id, item_noun, item_name)

      expect(described_class.reserve).to include(obj)
      expect(obj.id).to eq(item_id)
      expect(obj.noun).to eq(item_noun)
      expect(obj.name).to eq(item_name)
    end

    it 'initializes @@reserve from nil on first call' do
      expect(described_class.reserve).to be_nil

      described_class.new_reserve(item_id, item_noun, item_name)

      expect(described_class.reserve).to be_an(Array)
    end

    it 'appends multiple items' do
      first  = described_class.new_reserve('1', 'herb', 'golden herb')
      second = described_class.new_reserve('2', 'potion', 'blue potion')

      expect(described_class.reserve).to contain_exactly(first, second)
    end

    it 'converts integer id to string' do
      obj = described_class.new_reserve(279838, item_noun, item_name)

      expect(obj.id).to eq('279838')
    end
  end

  describe '.reserve' do
    it 'returns nil when @@reserve has never been seen' do
      expect(described_class.reserve).to be_nil
    end

    it 'returns a duplicate so mutations do not affect the registry' do
      obj = described_class.new_reserve('1', 'herb', 'golden herb')

      copy = described_class.reserve
      copy.clear

      expect(described_class.reserve).to include(obj)
    end
  end

  describe '.clear_reserve' do
    it 'initializes @@reserve to [] even when never seen' do
      expect(described_class.reserve).to be_nil

      described_class.clear_reserve

      expect(described_class.reserve).to eq([])
    end

    it 'empties @@reserve when it already has items' do
      described_class.new_reserve('1', 'herb', 'golden herb')
      expect(described_class.reserve).not_to be_nil

      described_class.clear_reserve

      expect(described_class.reserve).to eq([])
    end

    it 'allows new items to be added after clearing' do
      described_class.new_reserve('1', 'herb', 'golden herb')
      described_class.clear_reserve

      obj = described_class.new_reserve('2', 'potion', 'blue potion')

      expect(described_class.reserve).to contain_exactly(obj)
    end
  end

  describe '.clear_container' do
    it 'resets the specified container to an empty array' do
      described_class.new_inv('123', 'gem', 'ruby', 'container1')
      expect(described_class.containers['container1']).not_to be_empty

      described_class.clear_container('container1')

      expect(described_class.containers['container1']).to eq([])
    end
  end

  describe '.delete_container' do
    it 'removes the specified container from @@contents' do
      described_class.new_inv('123', 'gem', 'ruby', 'container1')
      expect(described_class.containers).to have_key('container1')

      described_class.delete_container('container1')

      expect(described_class.containers).not_to have_key('container1')
    end
  end

  describe '.clear_all_containers' do
    it 'clears all containers from @@contents' do
      described_class.new_inv('123', 'gem', 'ruby', 'container1')
      described_class.new_inv('456', 'gem', 'sapphire', 'container2')
      expect(described_class.containers.keys).to contain_exactly('container1', 'container2')

      described_class.clear_all_containers

      expect(described_class.containers).to be_empty
    end

    it 'does not affect @@inv' do
      described_class.new_inv('111', 'gem', 'diamond')
      described_class.new_inv('123', 'gem', 'ruby', 'container1')
      expect(described_class.inv).not_to be_nil

      described_class.clear_all_containers

      expect(described_class.inv).not_to be_nil
    end

    it 'allows new containers to be added after clearing' do
      described_class.new_inv('123', 'gem', 'ruby', 'container1')
      described_class.clear_all_containers

      obj = described_class.new_inv('456', 'gem', 'sapphire', 'container2')

      expect(described_class.containers).to have_key('container2')
      expect(described_class.containers['container2']).to include(obj)
    end
  end

  describe '.inv' do
    it 'returns nil when @@inv is empty' do
      expect(described_class.inv).to be_nil
    end

    it 'returns a duplicate of @@inv when not empty' do
      obj = described_class.new_inv('123', 'gem', 'ruby')

      inv = described_class.inv
      expect(inv).to include(obj)
    end
  end

  describe 'additional collection and lookup behavior' do
    it 'creates npc and stores initial status' do
      npc = described_class.new_npc('10', 'orc', 'an orc', 'stunned')

      expect(described_class.npcs.map(&:id)).to include('10')
      expect(npc.status).to eq('stunned')
    end

    it 'creates pc and supports status updates via #status=' do
      pc = described_class.new_pc('20', 'human', 'a human', 'standing')
      pc.status = 'webbed'

      expect(pc.status).to eq('webbed')
    end

    it 'returns nil for empty loot and duplicate for populated loot' do
      expect(described_class.loot).to be_nil

      described_class.new_loot('30', 'gem', 'a ruby')
      copy = described_class.loot
      copy.clear

      expect(described_class.loot.map(&:id)).to eq(['30'])
    end

    it 'returns duplicate hand objects from right_hand/left_hand readers' do
      described_class.new_right_hand('41', 'sword', 'a longsword')
      described_class.new_left_hand('42', 'shield', 'a shield')

      right = described_class.right_hand
      left = described_class.left_hand
      right.name = 'changed'
      left.name = 'changed'

      expect(described_class.right_hand.name).to eq('a longsword')
      expect(described_class.left_hand.name).to eq('a shield')
    end
  end

  describe '.[] lookup semantics' do
    before do
      described_class.new_inv('101', 'coin', 'a silver coin')
      described_class.new_loot('102', 'gem', 'a bright ruby')
      described_class.new_npc('103', 'orc', 'a cave orc')
      described_class.new_pc('104', 'elf', 'a tall elf')
      described_class.new_room_desc('105', 'statue', 'an obsidian statue')
      described_class.new_inv('106', 'box', 'small wooden box')
    end

    it 'finds by numeric string id' do
      expect(described_class['103']&.name).to eq('a cave orc')
    end

    it 'coerces integer id to string and continues lookup' do
      expect(described_class[104]&.name).to eq('a tall elf')
      expect(described_class).to have_received(:respond).with(/converted Integer 104 to String/)
    end

    it 'finds by noun lookup for single-token query' do
      expect(described_class['gem']&.id).to eq('102')
    end

    it 'finds by exact name and fallback suffix pattern' do
      expect(described_class['a bright ruby']&.id).to eq('102')
      expect(described_class['bright ruby']&.id).to eq('102')
    end

    it 'finds by regexp name lookup' do
      expect(described_class[/obsidian/]&.id).to eq('105')
    end

    it 'returns nil and logs errors for unsupported non-integer type' do
      expect(described_class[:bad]).to be_nil
      expect(described_class).to have_received(:respond).with(/supports String or Regexp only/)
      expect(Lich).to have_received(:log).with(/supports String or Regexp only/)
    end
  end

  describe 'status and target behavior' do
    it 'returns nil for known object without explicit status and gone for missing object' do
      obj = described_class.new_loot('201', 'coin', 'a coin')
      missing = described_class.new('999', 'rock', 'a rock')

      expect(obj.status).to be_nil
      expect(missing.status).to eq('gone')
    end

    it 'updates status only for npcs/pcs and ignores other objects' do
      npc = described_class.new_npc('202', 'orc', 'an orc')
      loot = described_class.new_loot('203', 'gem', 'a gem')

      npc.status = 'dead'
      loot.status = 'dead'

      expect(npc.status).to eq('dead')
      expect(loot.status).to be_nil
    end

    it 'returns duplicated container contents from instance #contents' do
      item = described_class.new_inv('204', 'gem', 'a sapphire', 'bag-1')
      bag = described_class.new('bag-1', 'bag', 'a canvas bag')

      duped = bag.contents
      duped.clear

      expect(item.id).to eq('204')
      expect(described_class.containers['bag-1'].map(&:id)).to eq(['204'])
    end

    it 'returns only valid visible targets with filter rules applied' do
      described_class.new_npc('301', 'orc', 'a cave orc', 'standing')
      described_class.new_npc('302', 'orc', 'animated guardian', 'standing')
      described_class.new_npc('303', 'tentacle', 'a kraken tentacle', 'standing')
      described_class.new_npc('304', 'tentacle', 'an ancient kraken tentacle', 'standing')
      described_class.new_npc('305', 'orc', 'a fallen orc', 'dead')
      XMLData.current_target_ids = %w[301 302 303 304 305 999]

      ids = described_class.targets.map(&:id)
      expect(ids).to contain_exactly('301', '304')
    end

    context 'when GemStone has reported on the creatures' do
      let(:reports) { {} }

      before do
        registry = Module.new
        stub_const('Lich::Gemstone::Creature', registry)
        allow(registry).to receive(:[]) { |id| reports.key?(id) ? double('creature', reported_enemy?: reports[id]) : nil }
      end

      it 'leaves out summoned minions and keeps enemies' do
        described_class.new_npc('301', 'troll', 'swamp troll')
        described_class.new_npc('302', 'imp', 'scrawny grey-skinned imp')
        described_class.new_npc('303', 'skeleton', 'jawless earth-stained skeleton')
        reports.merge!('301' => true, '302' => false, '303' => false)
        XMLData.current_target_ids = %w[301 302 303]

        expect(described_class.targets.map(&:id)).to eq(['301'])
      end

      it "keeps an enemy necromancer's animated corpse" do
        described_class.new_npc('301', 'troll', 'animated tomb troll')
        reports['301'] = true
        XMLData.current_target_ids = %w[301]

        expect(described_class.targets.map(&:id)).to eq(['301'])
      end

      it 'judges by name until the game reports (a mount, a freshly animated corpse)' do
        described_class.new_npc('301', 'mastodon', 'heavily armored battle mastodon')
        described_class.new_npc('302', 'nymph', 'animated sea nymph')
        described_class.new_npc('303', 'bandit', 'human bandit')
        reports.merge!('301' => nil, '302' => nil)
        XMLData.current_target_ids = %w[301 302 303]

        expect(described_class.targets.map(&:id)).to eq(%w[301 303])
      end
    end

    it 'returns non-present target ids as hidden_targets' do
      described_class.new_npc('301', 'orc', 'a cave orc', 'standing')
      XMLData.current_target_ids = %w[301 999 998]

      expect(described_class.hidden_targets).to contain_exactly('999', '998')
    end

    it 'resolves .target from npcs and pcs by current_target_id' do
      described_class.new_npc('301', 'orc', 'a cave orc', 'standing')
      described_class.new_pc('399', 'elf', 'an elf', 'standing')

      XMLData.current_target_id = '301'
      expect(described_class.target&.name).to eq('a cave orc')

      XMLData.current_target_id = '399'
      expect(described_class.target&.name).to eq('an elf')
    end

    it 'returns nil for dead when none, then returns only dead npcs when present' do
      described_class.new_npc('401', 'orc', 'an orc', 'standing')
      expect(described_class.dead).to be_nil

      dead = described_class.new_npc('402', 'orc', 'a corpse', 'dead')
      expect(described_class.dead.map(&:id)).to eq([dead.id])
    end
  end

  describe 'type/sellable loading behavior' do
    let(:base_xml) do
      <<~XML
        <data>
          <type name="weapon">
            <name>sword|blade</name>
            <noun>sword</noun>
            <exclude>toy</exclude>
          </type>
          <sellable name="gem">
            <name>ruby|sapphire</name>
            <noun>gem</noun>
            <exclude></exclude>
          </sellable>
        </data>
      XML
    end

    let(:custom_xml) do
      <<~XML
        <data>
          <type name="weapon">
            <name>dagger</name>
            <noun></noun>
            <exclude></exclude>
          </type>
          <sellable name="gem">
            <name></name>
            <noun></noun>
            <exclude>fake</exclude>
          </sellable>
        </data>
      XML
    end

    it 'loads base xml, merges custom xml, and supports type/sellable matching' do
      Dir.mktmpdir do |dir|
        base_file = File.join(dir, 'base.xml')
        custom_dir = File.join(dir, 'gameobj-custom')
        custom_file = File.join(custom_dir, 'gameobj-data.xml')

        File.write(base_file, base_xml)
        Dir.mkdir(custom_dir)
        File.write(custom_file, custom_xml)
        stub_const('DATA_DIR', dir)

        expect(described_class.load_data(base_file)).to be(true)

        sword = described_class.new('501', 'sword', 'a steel sword')
        dagger = described_class.new('502', 'knife', 'a sharp dagger')
        toy = described_class.new('503', 'sword', 'a toy sword')
        gem = described_class.new('504', 'gem', 'a sapphire')
        fake = described_class.new('505', 'gem', 'a fake sapphire')

        expect(sword.type).to include('weapon')
        expect(dagger.type).to include('weapon')
        expect(toy.type).to be_nil
        expect(gem.sellable).to include('gem')
        expect(fake.sellable).to be_nil
      end
    end

    describe 'custom file actions' do
      around { |example| Dir.mktmpdir { |dir| @dir = dir and example.run } }

      let(:official) do
        <<~XML
          <data>
            <type name="gem"><name>ruby</name><exclude>fake</exclude></type>
            <type name="toy"><name>doll</name></type>
            <type name="clothing"><noun>coat</noun><exclude>torn</exclude></type>
            <sellable name="gem"><name>ruby</name></sellable>
          </data>
        XML
      end

      def load_custom(entries, base: official)
        Dir.mkdir(File.join(@dir, 'gameobj-custom'))
        File.write(File.join(@dir, 'gameobj-data.xml'), base)
        File.write(File.join(@dir, 'gameobj-custom', 'gameobj-data.xml'), "<data>#{entries}</data>")
        stub_const('DATA_DIR', @dir)
        described_class.load_data
      end

      def type_of(name)
        described_class.new('801', name.split.last, name).type
      end

      it 'removes a category without touching the sellable of the same name' do
        expect(load_custom('<type name="gem" action="remove"/>')).to be(true)

        expect(described_class.type_data.keys).to eq(%w[toy clothing])
        expect(type_of('uncut ruby')).to be_nil
        expect(described_class.new('802', 'ruby', 'uncut ruby').sellable).to eq('gem')
      end

      it 'replaces every official pattern, including the exclude' do
        load_custom('<type name="clothing" action="replace"><noun>hat</noun></type>')

        expect(type_of('wool coat')).to be_nil
        expect(type_of('torn hat')).to eq('clothing')
        expect(described_class.type_data['clothing'].keys).to eq([:noun])
      end

      it 'renames a category in place, keeping official patterns and adding its own' do
        load_custom('<type name="gem" action="rename" to="jewels"><name>pebble</name></type>')

        expect(described_class.type_data.keys).to eq(%w[jewels toy clothing])
        expect(type_of('uncut ruby')).to eq('jewels')
        expect(type_of('odd pebble')).to eq('jewels')
        expect(type_of('fake ruby')).to be_nil
      end

      it 'applies entries in file order' do
        load_custom(<<~XML)
          <type name="gem" action="rename" to="held"/>
          <type name="toy" action="rename" to="gem"/>
          <type name="held" action="rename" to="toy"/>
        XML

        expect(type_of('uncut ruby')).to eq('toy')
        expect(type_of('rag doll')).to eq('gem')
      end

      it 'does not re-read the files on #type or #sellable when every category is removed' do
        load_custom(<<~XML)
          <type name="gem" action="remove"/>
          <type name="toy" action="remove"/>
          <type name="clothing" action="remove"/>
          <sellable name="gem" action="remove"/>
        XML
        allow(described_class).to receive(:load_data).and_call_original
        ruby = described_class.new('803', 'ruby', 'uncut ruby')

        expect(ruby.type).to be_nil
        expect(ruby.sellable).to be_nil
        expect(described_class).not_to have_received(:load_data)
      end

      it 'does not re-read the files on #sellable when only the sellable categories are removed' do
        load_custom('<sellable name="gem" action="remove"/>')
        allow(described_class).to receive(:load_data).and_call_original

        expect(described_class.new('804', 'ruby', 'uncut ruby').sellable).to be_nil
        expect(described_class).not_to have_received(:load_data)
      end

      {
        'an unknown action'                  => ['<type name="gem" action="delete"/>', /unknown action/],
        'a category that does not exist'     => ['<type name="gme" action="remove"/>', /"gme".*no such category/],
        'a rename without a new name'        => ['<type name="gem" action="rename"/>', /missing the to=/],
        'a rename onto an existing category' => ['<type name="gem" action="rename" to="toy"/>', /"toy" already exists/]
      }.each do |problem, (entry, warning)|
        it "warns about and skips #{problem}, still applying later entries" do
          expect(load_custom("#{entry}<type name=\"clothing\" action=\"remove\"/>")).to be(true)

          expect(described_class).to have_received(:echo).with(warning).once
          expect(described_class.type_data.keys).to eq(%w[gem toy])
          expect(type_of('uncut ruby')).to eq('gem')
        end
      end

      it 'keeps the official category when a replacement pattern is invalid' do
        expect(load_custom('<type name="gem" action="replace"><name>(</name></type>')).to be(false)

        expect(type_of('uncut ruby')).to eq('gem')
      end

      it 'ignores action attributes in the official file' do
        load_custom('', base: '<data><type name="gem" action="remove"><name>ruby</name></type></data>')

        expect(type_of('uncut ruby')).to eq('gem')
      end
    end

    it 'preserves verbatim whitespace in classification regexes' do
      # type/name patterns are compiled to regexes and matched against the
      # object name. The loader must not collapse the double space, or an item
      # whose name has two spaces would stop classifying (regression guard for
      # the REXML -> Ox conversion: Ox collapses whitespace unless told not to).
      Dir.mktmpdir do |dir|
        base_file = File.join(dir, 'base.xml')
        # noun is a non-matching value so this asserts purely on the name regex
        File.write(base_file, "<data><type name=\"pole\"><name>war  blade</name><noun>halberd</noun></type></data>")
        stub_const('DATA_DIR', dir)

        expect(described_class.load_data(base_file)).to be(true)
        expect(described_class.type_data['pole'][:name].source).to eq('war  blade')
        expect(described_class.new('601', 'staff', 'a war  blade').type).to include('pole')
        expect(described_class.new('602', 'staff', 'a war blade').type).to be_nil
      end
    end

    it 'caches type results under a composite noun|name|full_name key' do
      Dir.mktmpdir do |dir|
        base_file = File.join(dir, 'base.xml')
        File.write(base_file, base_xml)
        stub_const('DATA_DIR', dir)

        expect(described_class.load_data(base_file)).to be(true)
        obj = described_class.new('506', 'sword', 'a steel sword')

        expect(obj.type).to eq('weapon')
        # noun "sword", name "a steel sword", full_name "a steel sword" (no before/after)
        expect(described_class.type_cache['sword|a steel sword|a steel sword']).to eq('weapon')
      end
    end

    it 'returns false and reports when base file is missing' do
      stub_const('DATA_DIR', Dir.mktmpdir)

      expect(described_class.load_data('/definitely/missing.xml')).to be(false)
      expect(described_class).to have_received(:echo).with(/file does not exist/)
    end

    it 'returns false when xml is malformed' do
      Dir.mktmpdir do |dir|
        file = File.join(dir, 'bad.xml')
        File.write(file, '<data><type name="x"><name>oops</data>')
        stub_const('DATA_DIR', dir)

        expect(described_class.load_data(file)).to be(false)
        expect(described_class).to have_received(:echo).with(/GameObj\.load_data/)
      end
    end

    it 'degrades #type/#sellable to nil (never raises) when the data file is missing' do
      # A missing/mid-download/corrupt gameobj-data.xml makes load_data nil the
      # data hashes (not {}). type/sellable must degrade to nil rather than raise
      # NoMethodError on nil (via matching_data_keys on the first call, or the
      # nil.empty? reload guard on later calls) -- they are public API on every
      # GameObj, and now on every Inventory::Item.
      stub_const('DATA_DIR', Dir.mktmpdir)
      described_class.class_variable_set(:@@type_data, {})
      described_class.class_variable_set(:@@sellable_data, {})
      described_class.class_variable_set(:@@data_loaded, false)
      obj = described_class.new('900', 'rapier', 'a rapier')

      allow(described_class).to receive(:load_data).and_call_original

      expect { obj.type }.not_to raise_error # first call: load_data fails, data -> nil
      expect(obj.type).to be_nil # later call: nil data, reload guard holds
      expect { obj.sellable }.not_to raise_error
      expect(obj.sellable).to be_nil
      expect(described_class).to have_received(:load_data).once # a failed load is not retried
    end

    it 'reload delegates to load_data with filename' do
      expect(described_class).to receive(:load_data).with('custom.xml')
      described_class.reload('custom.xml')
    end

    it 'merge_data unions regexes and passes through non-regex' do
      a = /sword/
      b = /dagger/

      expect(described_class.merge_data(a, b)).to be_a(Regexp)
      expect(described_class.merge_data(nil, b)).to eq(b)
    end

    describe 'full_name classification (matches composed before_name + name + after_name)' do
      it 'classifies a type via full_name when the bare name does not match' do
        Dir.mktmpdir do |dir|
          file = File.join(dir, 'gameobj-data.xml')
          File.write(file, '<data><type name="magic"><full_name>glowing wand</full_name></type></data>')
          stub_const('DATA_DIR', dir)

          expect(described_class.load_data(file)).to be(true)
          # full_name "wand" does not match the pattern; "glowing wand" does
          expect(described_class.new('701', 'wand', 'wand').type).to be_nil
          expect(described_class.new('702', 'wand', 'wand', 'glowing').type).to include('magic')
        end
      end

      it 'classifies a sellable via full_name using before_name and after_name text' do
        Dir.mktmpdir do |dir|
          file = File.join(dir, 'gameobj-data.xml')
          xml = '<data><sellable name="charged"><full_name>enruned .* of power</full_name></sellable></data>'
          File.write(file, xml)
          stub_const('DATA_DIR', dir)

          expect(described_class.load_data(file)).to be(true)
          expect(described_class.new('703', 'rod', 'rod').sellable).to be_nil
          expect(described_class.new('704', 'rod', 'rod', 'enruned', 'of power').sellable).to include('charged')
        end
      end

      it 'leaves name/noun matching unchanged when no full_name pattern is present' do
        Dir.mktmpdir do |dir|
          file = File.join(dir, 'gameobj-data.xml')
          File.write(file, '<data><type name="weapon"><name>sword</name></type></data>')
          stub_const('DATA_DIR', dir)

          expect(described_class.load_data(file)).to be(true)
          expect(described_class.new('705', 'sword', 'a sword').type).to include('weapon')
          expect(described_class.new('706', 'gem', 'a gem').type).to be_nil
        end
      end

      it 'does not let same-name objects with different before_name collide' do
        # Regression guard for the cache-key change: the type cache is keyed by a
        # composite of noun|name|full_name, not name alone. Two objects sharing
        # name "wand" but differing in before_name must not share a cache entry,
        # or the second (queried after the first populates the cache) would
        # inherit the first's classification.
        Dir.mktmpdir do |dir|
          file = File.join(dir, 'gameobj-data.xml')
          File.write(file, '<data><type name="magic"><full_name>glowing wand</full_name></type></data>')
          stub_const('DATA_DIR', dir)

          expect(described_class.load_data(file)).to be(true)
          plain   = described_class.new('707', 'wand', 'wand')            # full_name "wand"
          glowing = described_class.new('708', 'wand', 'wand', 'glowing') # full_name "glowing wand"

          expect(plain.type).to be_nil             # populates cache under plain's key
          expect(glowing.type).to include('magic') # distinct composite key -> no collision
        end
      end

      it 'does not let same-full_name objects with different noun collide' do
        # The matcher also reads noun, so the composite cache key includes it:
        # two objects with an identical full_name but different noun classify
        # independently even though the type entry matches on noun only.
        Dir.mktmpdir do |dir|
          file = File.join(dir, 'gameobj-data.xml')
          File.write(file, '<data><type name="blade"><noun>sword</noun></type></data>')
          stub_const('DATA_DIR', dir)

          expect(described_class.load_data(file)).to be(true)
          match_noun = described_class.new('709', 'sword',  'a gleaming blade') # full_name "a gleaming blade"
          other_noun = described_class.new('710', 'dagger', 'a gleaming blade') # same full_name, noun differs

          expect(match_noun.type).to include('blade') # populates cache under its key
          expect(other_noun.type).to be_nil           # different noun -> distinct key, no collision
        end
      end
    end
  end

  describe 'GameObj instance' do
    describe '#initialize' do
      it 'sets id, noun, name, before_name, after_name' do
        obj = described_class.new('123', 'gem', 'ruby', 'before', 'after')

        expect(obj.id).to eq('123')
        expect(obj.noun).to eq('gem')
        expect(obj.name).to eq('ruby')
        expect(obj.before_name).to eq('before')
        expect(obj.after_name).to eq('after')
      end

      it 'converts lapis lazuli noun to lapis' do
        obj = described_class.new('123', 'lapis lazuli', 'blue lapis lazuli')

        expect(obj.noun).to eq('lapis')
      end

      it 'converts Hammer of Kai noun to hammer' do
        obj = described_class.new('123', 'Hammer of Kai', 'some hammer')

        expect(obj.noun).to eq('hammer')
      end

      it 'converts ball and chain noun to ball' do
        obj = described_class.new('123', 'ball and chain', 'iron ball')

        expect(obj.noun).to eq('ball')
      end

      it 'converts pearl to mother-of-pearl when the name says mother-of-pearl' do
        obj = described_class.new('123', 'pearl', 'a mother-of-pearl button')

        expect(obj.noun).to eq('mother-of-pearl')
      end

      it 'keeps a plain pearl noun as pearl' do
        obj = described_class.new('123', 'pearl', 'a black pearl')

        expect(obj.noun).to eq('pearl')
      end

      # The server can pad a link noun, e.g. the DR stream's
      # <a exist="201844186" noun=" moth">void-black umbral moth</a>.
      context 'when the server pads the noun with whitespace' do
        it 'strips a leading space' do
          expect(described_class.new('1', ' moth', 'void-black umbral moth').noun).to eq('moth')
        end

        it 'strips a trailing space' do
          expect(described_class.new('1', 'moth ', 'void-black umbral moth').noun).to eq('moth')
        end

        it 'strips leading and trailing whitespace, including tabs and newlines' do
          expect(described_class.new('1', " \tmoth\n ", 'void-black umbral moth').noun).to eq('moth')
        end

        it 'keeps an unpadded noun unchanged' do
          expect(described_class.new('1', 'moth', 'void-black umbral moth').noun).to eq('moth')
        end

        it 'keeps inner spaces of a multi-word noun' do
          expect(described_class.new('1', ' ball and chain ', 'iron ball').noun).to eq('ball')
          expect(described_class.new('1', ' mother of pearl ', 'shell').noun).to eq('mother of pearl')
        end

        it 'still applies the special cases after stripping' do
          expect(described_class.new('1', ' lapis lazuli', 'blue lapis lazuli').noun).to eq('lapis')
          expect(described_class.new('1', 'Hammer of Kai ', 'some hammer').noun).to eq('hammer')
          expect(described_class.new('1', ' pearl ', 'a mother-of-pearl button').noun).to eq('mother-of-pearl')
          expect(described_class.new('1', ' pearl ', 'a black pearl').noun).to eq('pearl')
        end

        it 'keeps a nil noun nil' do
          expect(described_class.new('1', nil, 'something').noun).to be_nil
        end

        it 'keeps an empty noun empty, and reduces an all-whitespace noun to empty' do
          expect(described_class.new('1', '', 'something').noun).to eq('')
          expect(described_class.new('1', '   ', 'something').noun).to eq('')
        end

        it 'does not mutate the caller string' do
          raw = +' moth'
          described_class.new('1', raw, 'void-black umbral moth')

          expect(raw).to eq(' moth')
        end

        it 'strips a padded noun on a frozen string without raising' do
          expect(described_class.new('1', ' moth'.freeze, 'void-black umbral moth').noun).to eq('moth')
        end

        # The factories normalize once for the index key and GameObj.new
        # normalizes again, so every mapping must be a fixed point.
        it 'is idempotent for every special case' do
          [
            [' moth ', 'void-black umbral moth'],
            ['lapis lazuli', 'blue lapis lazuli'],
            ['Hammer of Kai', 'some hammer'],
            ['ball and chain', 'iron ball'],
            ['pearl', 'a mother-of-pearl button'],
            ['pearl', 'a black pearl'],
            [nil, 'something'],
            ['   ', 'something']
          ].each do |raw, name|
            once = described_class.new('1', raw, name).noun
            twice = described_class.new('1', once, name).noun

            expect(twice).to eq(once), "#{raw.inspect} -> #{once.inspect} -> #{twice.inspect}"
          end
        end
      end
    end

    describe 'padded server nouns through the registry factories' do
      it 'new_npc stores the stripped noun and finds it by noun' do
        described_class.new_npc('201844186', ' moth', 'void-black umbral moth')

        expect(described_class.npcs.map(&:noun)).to eq(['moth'])
        expect(described_class.npcs.find { |npc| npc.noun == 'moth' }).not_to be_nil
        expect(described_class['moth']&.id).to eq('201844186')
      end

      it 'new_loot stores the stripped noun' do
        expect(described_class.new_loot('2', 'coin ', 'a silver coin').noun).to eq('coin')
      end

      it 'new_pc stores the stripped noun' do
        expect(described_class.new_pc('3', ' Someone', 'Someone').noun).to eq('Someone')
      end

      it 'new_inv stores the stripped noun, in and out of a container' do
        expect(described_class.new_inv('4', ' pouch', 'a gem pouch').noun).to eq('pouch')
        expect(described_class.new_inv('5', ' gem ', 'a ruby', 'container1').noun).to eq('gem')
      end

      it 'new_right_hand and new_left_hand store the stripped noun' do
        described_class.new_right_hand('6', ' sword', 'a steel sword')
        described_class.new_left_hand('7', 'shield ', 'a wooden shield')

        expect(described_class.right_hand.noun).to eq('sword')
        expect(described_class.left_hand.noun).to eq('shield')
      end

      it 'targets still filters an appendage whose noun arrives padded' do
        described_class.new_npc('8', ' tentacle', 'a slimy tentacle')
        described_class.new_npc('9', ' moth', 'void-black umbral moth')
        XMLData.current_target_ids = %w[8 9]

        expect(described_class.targets.map(&:id)).to eq(['9'])
      end

      it 'leaves an unpadded noun (the GemStone shape) unchanged' do
        expect(described_class.new_npc('10', 'kobold', 'a kobold').noun).to eq('kobold')
      end
    end

    # The same creature id can arrive padded (noun=" moth") in one room objs
    # component and unpadded (noun="moth") in the next. The reuse key must be
    # built from the normalized noun, or the index hands back a second object.
    describe 'reuse key built from the normalized noun' do
      let(:index) { described_class.class_variable_get(:@@index) }
      let(:name)  { 'void-black umbral moth' }

      # Index keys for the given ids only (the hand slots are pre-seeded).
      def keys_for(*ids)
        index.keys.select { |key| ids.include?(key.split('|', 2).first) }
      end

      [[' moth', 'moth'], ['moth', ' moth'], ['moth ', " \tmoth\n"]].each do |first, second|
        it "find_or_create returns the same object for #{first.inspect} then #{second.inspect}" do
          a = described_class.new_npc('201844186', first, name)
          b = described_class.new_npc('201844186', second, name)

          expect(b).to equal(a)
          expect(described_class.npcs.size).to eq(1)
          expect(keys_for('201844186')).to eq(["201844186|moth|#{name}"])
        end

        it "index_or_create returns the same object for #{first.inspect} then #{second.inspect}" do
          a = described_class.index_or_create('55', first, name)
          b = described_class.index_or_create('55', second, name)

          expect(b).to equal(a)
          expect(keys_for('55')).to eq(["55|moth|#{name}"])
        end
      end

      it 'keeps one npc entry across room objs refreshes that alternate padding' do
        objs = [' moth', 'moth', ' moth'].map do |noun|
          described_class.begin_room_objs
          obj = described_class.new_npc('201844186', noun, name, 'dead')
          described_class.commit_room_objs
          expect(described_class.npcs).to eq([obj])
          obj
        end

        expect(objs.uniq(&:object_id).size).to eq(1)
        expect(described_class.npcs.first.status).to eq('dead')
      end

      it 'keeps one npc entry when both forms arrive inside a single room objs refresh' do
        described_class.begin_room_objs
        a = described_class.new_npc('201844186', ' moth', name)
        b = described_class.new_npc('201844186', 'moth', name)
        described_class.commit_room_objs

        expect(b).to equal(a)
        expect(described_class.npcs.size).to eq(1)
      end

      it 'shares the object between a hand slot and the registries regardless of padding' do
        held = described_class.new_right_hand('6', ' sword', 'a steel sword')

        expect(described_class.new_inv('6', 'sword', 'a steel sword')).to equal(held)
      end

      it 'shares one key between a special-case noun and its normalized form (same id and name)' do
        a = described_class.new_loot('7', 'lapis lazuli', 'a blue lapis lazuli')
        b = described_class.new_loot('7', ' lapis', 'a blue lapis lazuli')

        expect(b).to equal(a)
        expect(a.noun).to eq('lapis')
        expect(keys_for('7')).to eq(['7|lapis|a blue lapis lazuli'])
      end

      it 'keys a pearl by its name-dependent normalized noun' do
        button = described_class.new_loot('8', ' pearl', 'a mother-of-pearl button')
        same   = described_class.new_loot('8', 'mother-of-pearl', 'a mother-of-pearl button')
        plain  = described_class.new_loot('9', 'pearl ', 'a black pearl')

        expect(same).to equal(button)
        expect(keys_for('8', '9')).to contain_exactly('8|mother-of-pearl|a mother-of-pearl button', '9|pearl|a black pearl')
        expect(plain.noun).to eq('pearl')
      end

      it 'still keeps distinct objects when the normalized noun differs' do
        a = described_class.new_npc('10', ' moth', name)
        b = described_class.new_npc('10', 'moths', name)

        expect(b).not_to equal(a)
      end

      it 'still keeps distinct objects when the name differs' do
        a = described_class.new_npc('11', ' moth', name)
        b = described_class.new_npc('11', 'moth', 'dead void-black umbral moth')

        expect(b).not_to equal(a)
      end

      it 'keeps the nil-noun key shape (empty segment)' do
        described_class.new_inv('12', nil, 'soft gem pouch')
        described_class.index_or_create('13', nil, 'other pouch')

        expect(keys_for('12', '13')).to contain_exactly('12||soft gem pouch', '13||other pouch')
      end

      it 'reduces an all-whitespace noun to the empty key segment, shared with nil' do
        a = described_class.new_inv('14', '   ', 'thing')
        b = described_class.new_inv('14', nil, 'thing')

        expect(b).to equal(a)
        expect(keys_for('14')).to eq(['14||thing'])
      end
    end

    describe '#full_name' do
      it 'returns name when before_name and after_name are nil' do
        obj = described_class.new('123', 'gem', 'ruby')

        expect(obj.full_name).to eq('ruby')
      end

      it 'includes before_name with space' do
        obj = described_class.new('123', 'gem', 'ruby', 'a')

        expect(obj.full_name).to eq('a ruby')
      end

      it 'includes after_name with space' do
        obj = described_class.new('123', 'gem', 'ruby', nil, '(glowing)')

        expect(obj.full_name).to eq('ruby (glowing)')
      end

      it 'includes both before_name and after_name' do
        obj = described_class.new('123', 'gem', 'ruby', 'a', '(glowing)')

        expect(obj.full_name).to eq('a ruby (glowing)')
      end
    end

    describe '#to_s' do
      it 'returns the noun' do
        obj = described_class.new('123', 'gem', 'ruby')

        expect(obj.to_s).to eq('gem')
      end
    end

    describe '#empty?' do
      it 'returns false' do
        obj = described_class.new('123', 'gem', 'ruby')

        expect(obj.empty?).to be false
      end
    end
  end

  # Pruning is driven off the game thread by Lich::Util::MemoryReleaser, which
  # calls prune_index! periodically; there is no insert-path auto-prune.
  describe '.prune_index!' do
    let(:index) { described_class.class_variable_get(:@@index) }

    before do
      # The outer before seeds two hand objects into the index; start from a
      # clean, empty index so entry counts in these examples are exact.
      index.clear
      described_class.class_variable_set(:@@right_hand, nil)
      described_class.class_variable_set(:@@left_hand, nil)
    end

    it 'removes stale, non-live entries and keeps live ones' do
      150.times { |i| described_class.new_npc((800_000 + i).to_s, 'wraith', "wraith #{i}") }
      described_class.clear_npcs # 150 stale entries left in the index
      120.times { |i| described_class.new_npc((900_000 + i).to_s, 'ghost', "ghost #{i}") } # live

      result = described_class.prune_index!(ttl: 0) # ttl 0 -> everything stale by age

      expect(result[:pruned]).to eq(150)
      expect(index.size).to eq(120) # the live ghosts survive
    end

    it 'never prunes an entry that is still live in a registry, regardless of age' do
      keeper = described_class.new_npc('123456', 'guardian', 'a stone guardian')

      result = described_class.prune_index!(ttl: 0)

      key = '123456|guardian|a stone guardian'
      expect(index.key?(key)).to be true
      expect(index[key].first).to equal(keeper)
      expect(result[:skipped_live]).to be >= 1
    end

    it 'prunes a stale variant even when a different-name entry shares its id' do
      # The same exist-id is seen first under one name (then cleared, so it goes
      # stale) and again under a different name that stays live. The live guard
      # keys on object identity, not id, so the stale variant - a distinct
      # instance held in no registry - must still be evicted even though a live
      # sibling shares its id. (An id-based guard would wrongly keep it.)
      described_class.new_npc('555', 'kobold', 'a kobold')
      described_class.clear_npcs # 'a kobold' entry is now stale, not live
      live = described_class.new_npc('555', 'kobold', 'a snarling kobold')

      described_class.prune_index!(ttl: 0)

      expect(index).not_to have_key('555|kobold|a kobold') # stale variant evicted
      expect(index['555|kobold|a snarling kobold'].first).to equal(live) # live sibling kept
    end
  end

  describe 'staged registry refresh (begin_*/commit_*)' do
    describe 'inv staging' do
      it 'keeps the previous snapshot visible until commit' do
        first = described_class.new_inv('1', 'gem', 'a ruby')
        expect(described_class.inv.map(&:id)).to eq(['1'])

        described_class.begin_inv
        described_class.new_inv('2', 'gem', 'a sapphire')

        # Mid-refresh: readers still see the prior complete snapshot, not the
        # half-built staging buffer.
        expect(described_class.inv.map(&:id)).to eq([first.id])

        described_class.commit_inv
        expect(described_class.inv.map(&:id)).to eq(['2'])
      end

      it 'never returns nil during a refresh that started from a populated registry' do
        described_class.new_inv('1', 'gem', 'a ruby')

        described_class.begin_inv
        # No items added yet this stream.
        expect(described_class.inv).not_to be_nil
        expect(described_class.inv.map(&:id)).to eq(['1'])

        described_class.commit_inv
      end

      it 'publishes an empty registry when the staged stream had no items' do
        described_class.new_inv('1', 'gem', 'a ruby')

        described_class.begin_inv
        described_class.commit_inv

        expect(described_class.inv).to be_nil
      end

      it 'commit is a no-op when no refresh was opened' do
        described_class.new_inv('1', 'gem', 'a ruby')

        described_class.commit_inv

        expect(described_class.inv.map(&:id)).to eq(['1'])
      end

      it 'reuses the same instance across a refresh via the shared index' do
        first = described_class.new_inv('1', 'gem', 'a ruby')

        described_class.begin_inv
        restaged = described_class.new_inv('1', 'gem', 'a ruby')
        described_class.commit_inv

        expect(restaged).to be(first)
      end
    end

    describe 'reserve staging' do
      it 'keeps the previous snapshot visible until commit' do
        described_class.new_reserve('1', 'herb', 'a sprig')
        described_class.begin_reserve
        described_class.new_reserve('2', 'herb', 'another sprig')

        expect(described_class.reserve.map(&:id)).to eq(['1'])

        described_class.commit_reserve
        expect(described_class.reserve.map(&:id)).to eq(['2'])
      end
    end

    describe 'room objs staging' do
      it 'swaps loot, npcs and npc status atomically' do
        described_class.new_npc('10', 'orc', 'an orc', 'standing')
        described_class.new_loot('11', 'gem', 'a ruby')

        described_class.begin_room_objs
        described_class.new_npc('20', 'kobold', 'a kobold', 'stunned')

        # Old room still visible mid-refresh.
        expect(described_class.npcs.map(&:id)).to eq(['10'])
        expect(described_class.loot.map(&:id)).to eq(['11'])

        described_class.commit_room_objs
        expect(described_class.npcs.map(&:id)).to eq(['20'])
        expect(described_class.loot).to be_nil
        expect(described_class['20'].status).to eq('stunned')
      end

      it 'applies a deferred status= to the staged npc and survives commit' do
        described_class.begin_room_objs
        npc = described_class.new_npc('20', 'kobold', 'a kobold')

        # Mirrors xmlparser setting status on the just-created npc in a later
        # text callback, while the refresh is still open.
        npc.status = 'dead'

        described_class.commit_room_objs
        expect(described_class['20'].status).to eq('dead')
      end

      it 'an empty room objs stream clears stale npcs and loot on commit' do
        described_class.new_npc('10', 'orc', 'an orc', 'standing')
        described_class.new_loot('11', 'gem', 'a ruby')

        described_class.begin_room_objs
        described_class.commit_room_objs

        expect(described_class.npcs).to be_nil
        expect(described_class.loot).to be_nil
      end
    end

    describe 'room players staging' do
      it 'swaps pcs and pc status atomically' do
        described_class.new_pc('30', 'elf', 'an elf', 'standing')

        described_class.begin_room_players
        described_class.new_pc('31', 'dwarf', 'a dwarf', 'sitting')

        expect(described_class.pcs.map(&:id)).to eq(['30'])

        described_class.commit_room_players
        expect(described_class.pcs.map(&:id)).to eq(['31'])
        expect(described_class['31'].status).to eq('sitting')
      end
    end

    describe 'status visibility while a refresh is open' do
      it 'reports a staged-only object by its staged status rather than gone' do
        described_class.begin_room_players
        staged = described_class.new_pc('-31', 'dwarf', 'a dwarf', 'sitting')

        expect(staged.status).to eq('sitting')
      end

      it 'reports nil, not gone, for a staged object with no status yet' do
        described_class.begin_room_players
        staged = described_class.new_pc('-31', 'dwarf', 'a dwarf', nil)

        expect(staged.status).to be_nil
      end

      it 'keeps the published status visible and does not leak the staged value' do
        # find_or_create dedupes on id|noun|name, so re-seeing the same pc during
        # a refresh yields the *same instance* that is still published. A reader
        # must continue to see the committed snapshot until commit.
        described_class.new_pc('-30', 'elf', 'an elf', 'standing')
        published = described_class.pcs.first

        described_class.begin_room_players
        staged = described_class.new_pc('-30', 'elf', 'an elf', nil)

        expect(staged).to equal(published)
        expect(published.status).to eq('standing')
      end

      it 'still reports gone for an object absent from every registry' do
        described_class.begin_room_players
        described_class.new_pc('-31', 'dwarf', 'a dwarf', 'sitting')

        expect(described_class.new('-99', 'ghost', 'a ghost').status).to eq('gone')
      end

      it 'reports gone once a pc is dropped by a committed refresh' do
        described_class.new_pc('-30', 'elf', 'an elf', 'standing')
        departed = described_class.pcs.first

        described_class.begin_room_players
        described_class.commit_room_players

        expect(departed.status).to eq('gone')
      end

      it 'reports gone once an abandoned refresh is discarded' do
        described_class.begin_room_players
        staged = described_class.new_pc('-31', 'dwarf', 'a dwarf', 'sitting')
        described_class.discard_staged_refreshes

        expect(staged.status).to eq('gone')
      end

      it 'exposes the gone sentinel frozen so it cannot be mutated in place' do
        missing = described_class.new('-99', 'ghost', 'a ghost')

        expect(missing.status).to be_frozen
        expect { missing.status.concat(' away') }.to raise_error(FrozenError)
      end
    end

    describe 'room desc staging' do
      it 'keeps the previous snapshot visible until commit' do
        described_class.new_room_desc('40', 'statue', 'a statue')

        described_class.begin_room_desc
        described_class.new_room_desc('41', 'fountain', 'a fountain')

        expect(described_class.room_desc.map(&:id)).to eq(['40'])

        described_class.commit_room_desc
        expect(described_class.room_desc.map(&:id)).to eq(['41'])
      end
    end

    describe 'familiar staging' do
      it 'swaps all four familiar registries atomically' do
        described_class.new_fam_npc('50', 'orc', 'an orc')
        described_class.new_fam_loot('51', 'gem', 'a ruby')
        described_class.new_fam_pc('52', 'elf', 'an elf')
        described_class.new_fam_room_desc('53', 'statue', 'a statue')

        described_class.begin_familiar
        described_class.new_fam_npc('60', 'troll', 'a troll')

        expect(described_class.fam_npcs.map(&:id)).to eq(['50'])
        expect(described_class.fam_loot.map(&:id)).to eq(['51'])
        expect(described_class.fam_pcs.map(&:id)).to eq(['52'])
        expect(described_class.fam_room_desc.map(&:id)).to eq(['53'])

        described_class.commit_familiar
        expect(described_class.fam_npcs.map(&:id)).to eq(['60'])
        expect(described_class.fam_loot).to be_nil
        expect(described_class.fam_pcs).to be_nil
        expect(described_class.fam_room_desc).to be_nil
      end
    end

    describe 'container staging' do
      it 'keeps the previous container contents visible until commit' do
        described_class.new_inv('70', 'gem', 'a ruby', 'bag-1')

        described_class.begin_container('bag-1')
        described_class.new_inv('71', 'gem', 'a sapphire', 'bag-1')

        expect(described_class.containers['bag-1'].map(&:id)).to eq(['70'])

        described_class.commit_container('bag-1')
        expect(described_class.containers['bag-1'].map(&:id)).to eq(['71'])
      end

      it 'commit_all_containers publishes every open buffer at once' do
        described_class.begin_container('bag-1')
        described_class.new_inv('71', 'gem', 'a sapphire', 'bag-1')
        described_class.begin_container('bag-2')
        described_class.new_inv('72', 'gem', 'an emerald', 'bag-2')

        described_class.commit_all_containers

        expect(described_class.containers['bag-1'].map(&:id)).to eq(['71'])
        expect(described_class.containers['bag-2'].map(&:id)).to eq(['72'])
      end

      it 'commit_all_containers is a no-op when nothing is staged' do
        described_class.new_inv('70', 'gem', 'a ruby', 'bag-1')

        expect { described_class.commit_all_containers }.not_to(change { described_class.containers })
      end

      it 'delete_container aborts an open refresh so commit cannot resurrect the key' do
        described_class.new_inv('70', 'gem', 'a ruby', 'bag-1')

        described_class.begin_container('bag-1')
        described_class.delete_container('bag-1')
        described_class.commit_all_containers

        expect(described_class.containers).not_to have_key('bag-1')
      end

      it 'clear_all_containers aborts open refreshes too' do
        described_class.begin_container('bag-1')
        described_class.new_inv('71', 'gem', 'a sapphire', 'bag-1')

        described_class.clear_all_containers
        described_class.commit_all_containers

        expect(described_class.containers).to be_empty
      end
    end

    describe 'deferred metadata during a staged refresh' do
      # find_or_create returns the shared, still-published instance, so a
      # differing before_name/after_name observed mid-refresh must NOT mutate it
      # until the refresh commits, must roll back if the refresh is discarded, and
      # must stay scoped to its own staging buffer.

      it 'does not publish a changed after_name until the container refresh commits' do
        described_class.new_inv('10', 'gem', 'ruby', '20', nil, '(old detail)')

        described_class.begin_container('20')
        described_class.new_inv('10', 'gem', 'ruby', '20', nil, '(new detail)')

        expect(described_class.containers['20'].first.after_name).to eq('(old detail)')

        described_class.commit_container('20')
        expect(described_class.containers['20'].first.after_name).to eq('(new detail)')
      end

      it 'defers a worn-inv metadata change until commit_inv' do
        described_class.new_inv('10', 'gem', 'ruby', nil, 'get #10')

        described_class.begin_inv
        described_class.new_inv('10', 'gem', 'ruby', nil, 'get #10 fast')
        expect(described_class.inv.first.before_name).to eq('get #10')

        described_class.commit_inv
        expect(described_class.inv.first.before_name).to eq('get #10 fast')
      end

      it 'still refreshes metadata immediately for a non-staged observation' do
        described_class.new_inv('30', 'gem', 'opal', '40', nil, '(det A)')
        described_class.new_inv('30', 'gem', 'opal', '40', nil, '(det B)')

        expect(described_class.containers['40'].first.after_name).to eq('(det B)')
      end

      %i[abort_container discard_staged_refreshes clear_all_containers].each do |discard|
        it "leaves the published metadata intact when the refresh ends via #{discard}" do
          described_class.new_inv('10', 'gem', 'ruby', '20', nil, '(old detail)')

          described_class.begin_container('20')
          described_class.new_inv('10', 'gem', 'ruby', '20', nil, '(new detail)')
          discard == :abort_container ? described_class.abort_container('20') : described_class.public_send(discard)

          # ...and a later unrelated committing refresh of the same instance must
          # not resurrect the discarded value (the pending entry is dropped, not
          # merely detached from its buffer).
          described_class.begin_inv
          described_class.new_inv('10', 'gem', 'ruby', nil, nil, nil)
          described_class.commit_inv

          obj = described_class['10']
          expect(obj.after_name).to eq('(old detail)')
        end
      end

      it 'drops the prior buffer\'s deferral when a container refresh is restarted' do
        # The restart replaces container 20's contents (obj 10 is not re-observed),
        # so hold the instance directly -- it is no longer in any registry.
        obj = described_class.new_inv('10', 'gem', 'ruby', '20', 'get #10 in #20')

        described_class.begin_container('20')
        described_class.new_inv('10', 'gem', 'ruby', '20', 'get #10 in #30') # deferred
        described_class.begin_container('20')                                # restart drops it
        described_class.new_inv('99', 'gem', 'other', '20', nil)
        described_class.commit_container('20')

        expect(obj.before_name).to eq('get #10 in #20')
      end

      it 'drops the prior buffer\'s deferral when a worn-inv refresh is restarted' do
        obj = described_class.new_inv('10', 'gem', 'ruby', nil, 'get #10')

        described_class.begin_inv
        described_class.new_inv('10', 'gem', 'ruby', nil, 'get #10 fast') # deferred
        described_class.begin_inv                                         # restart drops it
        described_class.new_inv('10', 'gem', 'ruby', nil, nil)
        described_class.commit_inv

        expect(obj.before_name).to eq('get #10')
        # the orphaned entry must not linger (no unbounded @@pending_metadata growth)
        expect(described_class.class_variable_get(:@@pending_metadata)).to be_empty
      end

      it 'keeps each open container\'s deferral scoped to its own buffer' do
        described_class.new_inv('10', 'gem', 'ruby', '20', 'get #10 in #20')

        described_class.begin_container('20')
        described_class.begin_container('30')
        described_class.new_inv('10', 'gem', 'ruby', '20', 'get #10 in #20b')
        described_class.new_inv('10', 'gem', 'ruby', '30', 'get #10 in #30')

        described_class.commit_container('20')
        expect(described_class.containers['20'].first.before_name).to eq('get #10 in #20b')

        described_class.commit_container('30')
        expect(described_class.containers['30'].first.before_name).to eq('get #10 in #30')
      end

      it 'merges before and after fields independently within one refresh' do
        described_class.new_inv('10', 'gem', 'ruby', '20', 'old ruby', '(old tail)')

        described_class.begin_container('20')
        described_class.new_inv('10', 'gem', 'ruby', '20', 'new ruby', nil) # before only
        described_class.new_inv('10', 'gem', 'ruby', '20', nil, '(new tail)') # after only
        described_class.commit_container('20')

        obj = described_class.containers['20'].first
        expect(obj.before_name).to eq('new ruby')
        expect(obj.after_name).to eq('(new tail)')
      end

      it 'lets an observation that returns to the published value supersede an intermediate one' do
        described_class.new_inv('10', 'gem', 'ruby', '20', nil, '(old detail)')

        described_class.begin_container('20')
        described_class.new_inv('10', 'gem', 'ruby', '20', nil, '(intermediate detail)')
        described_class.new_inv('10', 'gem', 'ruby', '20', nil, '(old detail)')
        described_class.commit_container('20')

        expect(described_class.containers['20'].first.after_name).to eq('(old detail)')
      end

      context 'during a full INV LIST refresh (begin_all_containers)' do
        it 'defers metadata until commit_all_containers_full' do
          described_class.new_inv('10', 'gem', 'ruby', '20', nil, '(old detail)')

          described_class.begin_inv
          described_class.begin_all_containers
          described_class.new_inv('10', 'gem', 'ruby', '20', nil, '(new detail)')

          expect(described_class.containers['20'].first.after_name).to eq('(old detail)')

          described_class.commit_all_containers_full
          described_class.commit_inv
          expect(described_class.containers['20'].first.after_name).to eq('(new detail)')
        end

        it 'rolls the metadata back when the listing is discarded via discard_inv_refresh' do
          described_class.new_inv('10', 'gem', 'ruby', '20', nil, '(old detail)')

          described_class.begin_inv
          described_class.begin_all_containers
          described_class.new_inv('10', 'gem', 'ruby', '20', nil, '(new detail)')
          described_class.discard_inv_refresh

          expect(described_class.containers['20'].first.after_name).to eq('(old detail)')
          expect(described_class.class_variable_get(:@@pending_metadata)).to be_empty
        end

        it 'drops the prior buffers\' deferral when the listing is restarted' do
          described_class.new_inv('10', 'gem', 'ruby', '20', nil, '(old detail)')

          described_class.begin_all_containers
          described_class.new_inv('10', 'gem', 'ruby', '20', nil, '(new detail)') # deferred
          described_class.begin_all_containers                                    # restart drops it
          described_class.new_inv('10', 'gem', 'ruby', '20', nil, '(old detail)')
          described_class.commit_all_containers_full

          expect(described_class.containers['20'].first.after_name).to eq('(old detail)')
          expect(described_class.class_variable_get(:@@pending_metadata)).to be_empty
        end
      end
    end

    describe 'prune safety during a refresh' do
      it 'never prunes an object held only in an open staging buffer' do
        described_class.begin_room_objs
        staged = described_class.new_npc('80', 'wraith', 'a wraith')

        # Aggressive prune (everything older than 0s is stale) must still skip
        # the in-flight staged object.
        described_class.prune_index!(ttl: 0)

        described_class.commit_room_objs
        expect(described_class.npcs.map(&:id)).to eq([staged.id])
        expect(described_class['80']).to be(staged)
      end
    end

    describe '.discard_staged_refreshes' do
      it 'drops an open container refresh so a later commit cannot publish it' do
        described_class.new_inv('70', 'gem', 'a ruby', 'bag-1')

        described_class.begin_container('bag-1')
        described_class.new_inv('71', 'gem', 'a sapphire', 'bag-1')

        described_class.discard_staged_refreshes
        described_class.commit_all_containers

        expect(described_class.containers['bag-1'].map(&:id)).to eq(['70'])
      end

      it 'leaves the published registries untouched' do
        described_class.new_npc('10', 'orc', 'an orc', 'standing')
        described_class.new_inv('1', 'cloak', 'a wool cloak')

        described_class.begin_room_objs
        described_class.new_npc('20', 'kobold', 'a kobold')
        described_class.begin_inv
        described_class.new_inv('2', 'tunic', 'a linen tunic')

        described_class.discard_staged_refreshes

        expect(described_class.npcs.map(&:id)).to eq(['10'])
        expect(described_class.inv.map(&:id)).to eq(['1'])
      end

      it 'closes every refresh so a subsequent commit is a no-op' do
        described_class.new_npc('10', 'orc', 'an orc', 'standing')

        described_class.begin_room_objs
        described_class.new_npc('20', 'kobold', 'a kobold')

        described_class.discard_staged_refreshes
        described_class.commit_room_objs

        expect(described_class.npcs.map(&:id)).to eq(['10'])
      end

      it 'routes later writes back to the published registry' do
        described_class.begin_inv
        described_class.discard_staged_refreshes

        described_class.new_inv('9', 'gem', 'an opal')

        expect(described_class.inv.map(&:id)).to eq(['9'])
      end

      it 'is a no-op when no refresh is open' do
        described_class.new_npc('10', 'orc', 'an orc', 'standing')

        expect { described_class.discard_staged_refreshes }
          .not_to(change { described_class.npcs.map(&:id) })
      end
    end
  end

  # A full INV LIST refresh (begin_all_containers) stages into its own dedicated
  # buffer, so an unrelated per-container refresh (begin_container -- e.g. a
  # clearContainer fill) that is in flight at the same time must never be
  # clobbered by the full refresh's whole-buffer discard or commit.
  describe 'INV LIST full refresh isolation from per-container refreshes' do
    # DR's INV LIST stages container contents only; the worn list belongs to the
    # worn-items stream, whose refresh may be open at the same moment.
    it 'discard_all_containers_refresh drops the listing but not an open worn-list refresh' do
      described_class.begin_inv                     # worn-items stream refresh in flight
      described_class.new_inv('1', 'cloak', 'a cloak')
      described_class.begin_all_containers          # INV LIST opens
      described_class.new_inv('99', 'ring', 'a ring', 'pouch')

      described_class.discard_all_containers_refresh

      expect(described_class.inv_refresh_open?).to be true
      described_class.commit_inv
      expect(described_class.inv.map(&:id)).to eq(['1'])
      described_class.commit_all_containers_full    # nothing left to publish
      expect(described_class.containers).not_to have_key('pouch')
    end

    it 'does not drop an unrelated in-flight container when the listing is discarded' do
      described_class.begin_all_containers          # INV LIST opens
      described_class.begin_container('backpack')   # unrelated clearContainer refresh
      described_class.new_inv('55', 'gem', 'a gem', 'backpack')

      described_class.discard_inv_refresh           # listing interrupted -- must not wipe backpack
      described_class.commit_all_containers         # next prompt publishes the per-container refresh

      expect(described_class.containers['backpack'].map(&:id)).to eq(['55'])
    end

    it 'does not publish an unrelated half-filled container when the listing commits' do
      described_class.begin_all_containers
      described_class.new_inv('99', 'ring', 'a ring', 'pouch') # a real INV LIST container
      described_class.begin_container('backpack')              # unrelated, still filling
      described_class.new_inv('55', 'gem', 'a gem', 'backpack')

      described_class.commit_all_containers_full # clean INV LIST terminator

      # The full commit publishes only its own containers, never the half-filled backpack.
      expect(described_class.containers).to have_key('pouch')
      expect(described_class.containers).not_to have_key('backpack')

      described_class.commit_all_containers         # prompt publishes the per-container refresh
      expect(described_class.containers['backpack'].map(&:id)).to eq(['55'])
    end

    it 'preserves an already-open per-container refresh when a full refresh starts' do
      described_class.begin_container('backpack')
      described_class.new_inv('55', 'gem', 'a gem', 'backpack')

      described_class.begin_all_containers          # INV LIST opens AFTER the per-container refresh
      described_class.new_inv('99', 'ring', 'a ring', 'pouch')
      described_class.commit_all_containers_full
      described_class.commit_all_containers

      expect(described_class.containers['backpack'].map(&:id)).to eq(['55'])
      expect(described_class.containers['pouch'].map(&:id)).to eq(['99'])
    end
  end
end
