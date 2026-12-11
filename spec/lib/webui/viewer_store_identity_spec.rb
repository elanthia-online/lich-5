# frozen_string_literal: true

require_relative '../../spec_helper'
require_relative '../../../lib/webui/viewer_store'

# Control identities decide which control a stale event, a viewer value or a
# draft belongs to after a redraw. These specs generate random unkeyed and keyed
# layouts, apply random edits while tracking which node is which, and check
# that an identity never leads to a control that merely took another's ID.
# A generated node; +tag+ is its true identity across edits and never enters a tree.
WebUIIdentitySpecNode = Struct.new(:tag, :type, :label, :content, :key, :children)

RSpec.describe Lich::WebUI::ViewerStore do
  let(:store) { described_class.new }

  def identities(tree)
    store.__send__(:control_identities, tree)
  end

  # Builds the delivered tree with TreeBuilder's IDs: a key, or the count of
  # unkeyed siblings before the component. Returns the tree and the tag at each ID.
  def build(node, cid = 'page:p', tags = {})
    tags[cid] = node.tag
    position = -1
    children = node.children.map do |child|
      segment = child.key || (position += 1)
      build(child, "#{cid}/#{child.type}:#{segment}", tags).first
    end
    props = { label: node.label, content: node.content, key: node.key }.compact
    [Lich::WebUI::Component.new(type: node.type, cid: cid, props: props, children: children), tags]
  end

  # Small alphabets on purpose, so look-alikes are common.
  def leaf(random, tags)
    case random.rand(3)
    when 0 then WebUIIdentitySpecNode.new(tags.next, :text, nil, %w[A B].sample(random: random), nil, [])
    when 1 then WebUIIdentitySpecNode.new(tags.next, :button, %w[Remove Save].sample(random: random), nil, nil, [])
    else WebUIIdentitySpecNode.new(tags.next, :checkbox, [nil, 'On'].sample(random: random), nil, nil, [])
    end
  end

  def subtree(random, tags, depth)
    return leaf(random, tags) if depth.zero? || random.rand(3).zero?

    children = Array.new(random.rand(4)) { subtree(random, tags, depth - 1) }
    WebUIIdentitySpecNode.new(tags.next, :stack, [nil, nil, 'Group'].sample(random: random), nil, nil, children)
  end

  def nodes(node, parent = nil, found = [])
    found << [node, parent]
    node.children.each { |child| nodes(child, node, found) }
    found
  end

  def keyed!(random, node)
    node.children.each do |child|
      child.key = random.rand(5).zero? ? "k#{child.tag}" : nil
      keyed!(random, child)
    end
  end

  # Inserts, removes, moves, relabels and rewrites nodes in place.
  def edit!(random, root, tags)
    all = nodes(root)
    containers = all.map(&:first).select { |node| node.type == :page || node.type == :stack }
    node, parent = all.drop(1).sample(random: random)
    case random.rand(5)
    when 0
      target = containers.sample(random: random)
      target.children.insert(random.rand(target.children.length + 1), subtree(random, tags, 1))
    when 1 then parent&.children&.delete(node)
    when 2
      return unless parent

      parent.children.delete(node)
      parent.children.insert(random.rand(parent.children.length + 1), node)
    when 3 then node.label = %w[Remove Save On].sample(random: random) if node && %i[button checkbox].include?(node.type)
    else node.content = %w[A B].sample(random: random) if node&.type == :text
    end
  end

  # Exact visible content of a component: every property a viewer cannot change.
  def content(component)
    [component.type, component.props.except(*described_class::VIEWER_PROPERTIES), component.children.map { |child| content(child) }]
  end

  # What surrounds +cid+ at each level of its path, exactly: the content of the
  # earlier unkeyed siblings, and the step's own content and key.
  def visible_prefix(tree, cid)
    path = [tree]
    path << path.last.children.find { |child| cid == child.cid || cid.start_with?("#{child.cid}/") } until path.last.nil? || path.last.cid == cid
    return if path.last.nil?

    path.each_cons(2).map do |parent, step|
      before = parent.children.take_while { |child| !child.equal?(step) }.select { |child| child.props[:key].nil? }
      [before.map { |child| content(child) }, content(step), step.props[:key]]
    end
  end

  def copy(node)
    WebUIIdentitySpecNode.new(node.tag, node.type, node.label, node.content, node.key, node.children.map { |child| copy(child) })
  end

  it 'never leads a control to one that was told apart from it before and still is' do
    checked = located = moved = kept = 0
    1500.times do |seed|
      random = Random.new(seed)
      tags = (1..).each
      root = WebUIIdentitySpecNode.new(tags.next, :page, nil, nil, nil, Array.new(1 + random.rand(5)) { subtree(random, tags, 2) })
      keyed!(random, root) if seed.odd?
      old_tree, old_tags = build(root)
      changed = copy(root)
      (1 + random.rand(3)).times { edit!(random, changed, tags) }
      new_tree, new_tags = build(changed)
      before = identities(old_tree)
      after = identities(new_tree)
      old_cids = old_tags.invert
      new_cids = new_tags.invert

      old_tags.each do |cid, tag|
        checked += 1
        target = after.locate(before, cid)
        kept += 1 if target == cid && before[cid].nil?
        next unless target

        located += 1
        moved += 1 if target != cid
        found = new_tags[target]
        next if found == tag

        if before[cid] && after[target] == before[cid]
          # Found by identity: acceptable only when the node there was not told
          # apart from this one before and still is, i.e. its own identity
          # changed, and the control acted on is not still told apart elsewhere.
          expect(before[old_cids[found]]).not_to eq(after[target]), "seed #{seed}: #{cid} led to pre-existing #{target}"
          expect(new_cids[tag] && after[new_cids[tag]]).not_to eq(before[cid]), "seed #{seed}: #{cid} still present"
        else
          # A look-alike kept its ID: it had no identity, everything before it and
          # its own content at every level must be visibly the same, and the node
          # there must not be another control the earlier tree could tell apart.
          expect(before[cid]).to be_nil, "seed #{seed}: identified #{cid} fell back to its position"
          expect(target).to eq(cid)
          expect(visible_prefix(new_tree, cid)).to eq(visible_prefix(old_tree, cid)), "seed #{seed}: #{cid} kept its ID after a change before it"
          expect(old_cids[found] && before[old_cids[found]]).to be_nil, "seed #{seed}: #{cid} kept its ID onto identifiable #{old_cids[found]}"
        end
      end
    end
    # The run must reach the interesting cases, not only trivial ones.
    expect(checked).to be > 10_000
    expect(located).to be > checked / 2
    expect(moved).to be > 1000
    expect(kept).to be > 500
  end

  def node(type, cid, children = [], **props)
    Lich::WebUI::Component.new(type: type, cid: cid, props: props, children: children)
  end

  # page > stack > rows of a text and a Remove; +above+ adds a status line first.
  def nested(names, above: false)
    rows = names.each_with_index.map do |name, index|
      row = "page:p/stack:0/stack:#{index}"
      node(:stack, row, [node(:text, "#{row}/text:0", content: name), node(:button, "#{row}/button:1", label: 'Remove')])
    end
    children = (above ? [node(:text, 'page:p/text:0', content: 'Saved')] : []) + [node(:stack, "page:p/stack:#{above ? 1 : 0}", rows.map { |row| rebase(row, above) })]
    node(:page, 'page:p', children)
  end

  def rebase(component, above)
    return component unless above

    cid = component.cid.sub('page:p/stack:0', 'page:p/stack:1')
    node(component.type, cid, component.children.map { |child| rebase(child, above) }, **component.props)
  end

  it 'tells rows with different text apart below a container, and follows them when the container moves' do
    before = identities(nested(%w[x y]))
    expect(before.by_cid.values).to all(be_truthy)
    after = identities(nested(%w[x y], above: true))
    expect(after.locate(before, 'page:p/stack:0/stack:0/button:1')).to eq('page:p/stack:1/stack:0/button:1')
    expect(after.locate(before, 'page:p/stack:0/stack:1/button:1')).to eq('page:p/stack:1/stack:1/button:1')
  end

  it 'keeps identities in a nested form when a status line in the same container changes' do
    form = lambda do |status|
      rows = %w[x y].each_with_index.map do |name, index|
        row = "page:p/stack:0/stack:#{index + 1}"
        node(:stack, row, [node(:text, "#{row}/text:0", content: name), node(:text_input, "#{row}/text_input:1", label: 'Count')])
      end
      node(:page, 'page:p', [node(:stack, 'page:p/stack:0', [node(:text, 'page:p/stack:0/text:0', content: status)] + rows)])
    end
    before = identities(form.call('Updated 1'))
    after = identities(form.call('Updated 2'))
    expect(after.locate(before, 'page:p/stack:0/stack:1/text_input:1')).to eq('page:p/stack:0/stack:1/text_input:1')
    expect(after.locate(before, 'page:p/stack:0/stack:2/text_input:1')).to eq('page:p/stack:0/stack:2/text_input:1')
  end

  it 'never lets an identified control fall back to its position onto a new row' do
    row = ->(cid, name) { node(:stack, cid, [node(:button, "#{cid}/button:0", label: 'Remove'), node(:text, "#{cid}/text:1", content: name)]) }
    before = identities(node(:page, 'page:p', [row.call('page:p/stack:0', 'X')]))
    after = identities(node(:page, 'page:p', [row.call('page:p/stack:0', 'Y'), row.call('page:p/stack:1', 'X')]))
    # X now has a look-alike, so its earlier identity is gone: refused, never Y's.
    expect(after.locate(before, 'page:p/stack:0/button:0')).to be_nil
  end

  it 'refuses the place of a removed look-alike to a different row appended after it' do
    row = ->(cid, name) { node(:stack, cid, [node(:button, "#{cid}/button:0", label: 'Remove'), node(:text, "#{cid}/text:1", content: name)]) }
    before = identities(node(:page, 'page:p', [row.call('page:p/stack:0', 'A'), row.call('page:p/stack:1', 'A')]))
    after = identities(node(:page, 'page:p', [row.call('page:p/stack:0', 'A'), row.call('page:p/stack:1', 'B')]))
    expect(after.locate(before, 'page:p/stack:1/button:0')).to be_nil
  end

  it 'tells rows apart by any visible property, such as long text in fragments' do
    row = ->(cid, text) { node(:stack, cid, [node(:text, "#{cid}/text:0", content: '', fragments: [text]), node(:button, "#{cid}/button:1", label: 'Remove')]) }
    before = identities(node(:page, 'page:p', [row.call('page:p/stack:0', 'A'), row.call('page:p/stack:1', 'B')]))
    after = identities(node(:page, 'page:p', [row.call('page:p/stack:0', 'B'), row.call('page:p/stack:1', 'A')]))
    expect(after.locate(before, 'page:p/stack:0/button:1')).to eq('page:p/stack:1/button:1')
  end

  it 'keeps a keyed control when only its label changes' do
    before = identities(node(:page, 'page:p', [node(:text_input, 'page:p/search', key: 'search', label: 'Search 4 items')]))
    after = identities(node(:page, 'page:p', [node(:text_input, 'page:p/search', key: 'search', label: 'Search 5 items')]))
    expect(after.locate(before, 'page:p/search')).to eq('page:p/search')
  end

  it 'gives every identity to at most one component of a tree' do
    200.times do |seed|
      random = Random.new(seed)
      tags = (1..).each
      root = WebUIIdentitySpecNode.new(tags.next, :page, nil, nil, nil, Array.new(1 + random.rand(6)) { subtree(random, tags, 3) })
      keyed!(random, root) if seed.even?
      tree, = build(root)
      found = identities(tree).by_cid.values.compact
      expect(found.uniq.length).to eq(found.length), "seed #{seed}"
    end
  end
end
