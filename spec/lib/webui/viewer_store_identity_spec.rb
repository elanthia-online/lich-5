# frozen_string_literal: true

require_relative '../../spec_helper'
require_relative '../../../lib/webui/viewer_store'

# Aligning two trees decides which control a stale event, a viewer value or a
# draft belongs to after a redraw. These specs generate random unkeyed and keyed
# layouts, apply random edits while tracking which node is which, and check
# that the alignment never leads to a control that merely took another's ID.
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

  # Gives a node and everything below it new true identities, as when a
  # component is replaced by another.
  def retag!(node, tags)
    node.tag = tags.next
    node.children.each { |child| retag!(child, tags) }
  end

  # Inserts, removes, moves, relabels and rewrites nodes in place; re-keys a
  # keyed node (a new item); moves a node to the end while a fresh one takes
  # the front, so a moved row and the row in its old place meet.
  def edit!(random, root, tags)
    all = nodes(root)
    containers = all.map(&:first).select { |node| node.type == :page || node.type == :stack }
    node, parent = all.drop(1).sample(random: random)
    case random.rand(7)
    when 5
      return unless node&.key

      node.key = "r#{tags.peek}"
      retag!(node, tags)
    when 6
      return unless parent

      parent.children.delete(node)
      parent.children.push(node)
      parent.children.unshift(subtree(random, tags, 1))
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

  def copy(node)
    WebUIIdentitySpecNode.new(node.tag, node.type, node.label, node.content, node.key, node.children.map { |child| copy(child) })
  end

  # The components from the page down to +cid+.
  def path(tree, cid)
    found = [tree]
    found << found.last.children.find { |child| cid == child.cid || cid.start_with?("#{child.cid}/") } until found.last.cid == cid
    found
  end

  # Checks one wrong landing: at the first level where the two paths part, the
  # earlier component and the one it led to must not be told apart by content
  # while one of them is still there unchanged (the earlier one where it is
  # now, or the later one where it was).
  def check_landing(seed, cid, target, trees, tags)
    (old_tree, new_tree), (old_tags, new_tags) = trees, tags
    old_cids, new_cids = old_tags.invert, new_tags.invert
    source, landed = path(old_tree, cid).zip(path(new_tree, target)).find { |was, now| old_tags[was.cid] != new_tags[now.cid] }
    return if content(source) == content(landed)

    still = new_cids[old_tags[source.cid]] && content(new_tree.find(new_cids[old_tags[source.cid]])) == content(source)
    expect(still).to be_falsey, "seed #{seed}: #{cid} led to #{target} while it is still at #{new_cids[old_tags[source.cid]]}"
    before = old_cids[new_tags[landed.cid]] && content(old_tree.find(old_cids[new_tags[landed.cid]])) == content(landed)
    expect(before).to be_falsey, "seed #{seed}: #{cid} led to #{target}, which was already #{old_cids[new_tags[landed.cid]]}"
  end

  it 'never leads a control to one that was told apart from it before and still is' do
    checked = located = moved = refused = 0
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
      loose = after.locator(before)
      strict = after.locator(before, strict: true)

      old_tags.each_key do |cid|
        checked += 1
        target = loose.call(cid)
        exact = strict.call(cid)
        # Strict follows a subset of what loose follows, to the same place.
        expect(exact).to be_nil.or(eq(target)), "seed #{seed}: strict #{cid} -> #{exact}, loose -> #{target.inspect}"
        refused += 1 if target && exact.nil?
        next unless target

        located += 1
        moved += 1 if target != cid
        check_landing(seed, cid, target, [old_tree, new_tree], [old_tags, new_tags]) unless new_tags[target] == old_tags[cid]
      end
    end
    # The run must reach the interesting cases, not only trivial ones.
    expect(checked).to be > 10_000
    expect(located).to be > checked / 2
    expect(moved).to be > 1000
    expect(refused).to be > 100
  end

  it 'agrees with an exhaustive search of every longest alignment on small sequences' do
    alignment = described_class::SiblingAlignment
    # Every longest common subsequence of a and b, as lists of [i, j] pairs.
    all_longest = lambda do |a, b|
      table = Array.new(a.length + 1) { Array.new(b.length + 1, 0) }
      (a.length - 1).downto(0) { |i| (b.length - 1).downto(0) { |j| table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : [table[i + 1][j], table[i][j + 1]].max } }
      walk = lambda do |i, j|
        return [[]] if i == a.length || j == b.length || table[i][j].zero?

        found = []
        found.concat(walk.call(i + 1, j + 1).map { |rest| [[i, j], *rest] }) if a[i] == b[j] && table[i][j] == table[i + 1][j + 1] + 1
        found.concat(walk.call(i + 1, j)) if table[i + 1][j] == table[i][j]
        found.concat(walk.call(i, j + 1)) if table[i][j + 1] == table[i][j]
        found.uniq
      end
      walk.call(0, 0)
    end
    random = Random.new(7)
    3000.times do
      a = Array.new(random.rand(7)) { random.rand(3) }
      b = Array.new(random.rand(7)) { random.rand(3) }
      followed, old_used, new_used = alignment.longest_matches(a, b)
      options = all_longest.call(a, b)
      a.each_index do |i|
        partners = options.map { |option| option.find { |pair| pair[0] == i }&.last }.uniq
        expect(followed[i]).to eq(partners.length == 1 ? partners.first : nil), "#{a} #{b} at #{i}: #{partners}"
        expect(old_used[i]).to eq(partners.any?), "#{a} #{b} at #{i}"
      end
      b.each_index { |j| expect(new_used[j]).to eq(options.any? { |option| option.any? { |pair| pair[1] == j } }), "#{a} #{b} new #{j}" }
    end
  end

  it 'gives the same answer in a narrow band as over the whole table, on long sequences' do
    alignment = described_class::SiblingAlignment
    random = Random.new(11)
    widened = 0
    800.times do
      a = Array.new(20 + random.rand(60)) { random.rand(4) }
      b = a.dup
      (random.rand(2).zero? ? 1 + random.rand(4) : 10 + random.rand(40)).times do
        random.rand(2).zero? ? b.insert(random.rand(b.length + 1), random.rand(4)) : b.delete_at(random.rand([b.length, 1].max))
      end
      widened += 1 if alignment.banded(a, b, [8, (a.length - b.length).abs].max).nil?
      expect(alignment.longest_matches(a, b)).to eq(alignment.banded(a, b, a.length + b.length)), "#{a} #{b}"
    end
    expect(widened).to be > 100
  end

  it 'pairs nothing by position in a stretch that holds an element some longest alignment matches' do
    alignment = described_class::SiblingAlignment
    # [A, Delete, A] -> [Delete, A, A]: which A stayed is ambiguous, so the
    # stretch is too, and a rotation must not be read as an edit in place.
    expect(alignment.map([1, 0, 1], [0, 1, 1])).to eq([nil, nil, nil])
    expect(alignment.map([2, 2, 0], [1, 2, 0])).to eq([nil, nil, 2])
    # A stretch of changed elements only is paired by position.
    expect(alignment.map([5, 1, 6], [5, 2, 6])).to eq([0, 1, 2])
  end

  it 'pairs an uneven stretch of changed elements by kinds that occur once, only while they keep their order' do
    alignment = described_class::SiblingAlignment
    budget = -> { [described_class::SiblingAlignment::CELL_LIMIT] }
    # Kinds 10 and 20 each once on both sides, in order: both pair.
    expect(alignment.map([1, 2], [3, 4, 5], budget.call, [[10, 20], [10, 30, 20]])).to eq([0, 2])
    # The same kinds crossed over: neither pairs, since which moved is unknown.
    expect(alignment.map([1, 2], [3, 4, 5], budget.call, [[10, 20], [20, 30, 10]])).to eq([nil, nil])
    # A kind twice on one side: not that one.
    expect(alignment.map([1, 2], [3, 4, 5], budget.call, [[10, 20], [10, 10, 20]])).to eq([nil, 2])
  end

  it 'gives up past its cell limit instead of guessing' do
    stub_const("#{described_class}::SiblingAlignment::CELL_LIMIT", 100)
    earlier = Array.new(60) { |index| index }
    expect(described_class::SiblingAlignment.map(earlier, earlier.reverse)).to all(be_nil)
    expect(described_class::SiblingAlignment.map(earlier, earlier)).to eq(earlier)
  end

  it 'pairs a long list whose every element changed by position, however long, instead of giving up' do
    earlier = Array.new(1024) { |index| index }
    later = Array.new(1024) { |index| 10_000 + index }
    expect(described_class::SiblingAlignment.map(earlier, later)).to eq(earlier)
    # Half changed: the unchanged half aligns, the changed one pairs in place.
    half = earlier.map { |index| index.even? ? index : 10_000 + index }
    expect(described_class::SiblingAlignment.map(earlier, half)).to eq(earlier)
  end

  it 'shares one cell budget among the alignments between a pair of trees' do
    group = ->(cid, values) { node(:stack, cid, values.each_with_index.map { |value, index| node(:text, "#{cid}/text:#{index}", content: value) }) }
    # The first line moved to the end: one banded pass of 2 x 17 x 41 cells each.
    values = Array.new(40) { |index| index.to_s }
    moved = values.rotate
    before = identities(page(group.call('page:p/stack:0', values), group.call('page:p/stack:1', values)))
    after = identities(page(group.call('page:p/stack:0', moved), group.call('page:p/stack:1', moved)))
    expect(after.locate(before, 'page:p/stack:1/text:1')).to eq('page:p/stack:1/text:0')
    stub_const("#{described_class}::SiblingAlignment::CELL_LIMIT", 2000)
    locate = after.locator(before)
    expect(locate.call('page:p/stack:0/text:1')).to eq('page:p/stack:0/text:0')
    expect(locate.call('page:p/stack:1/text:1')).to be_nil
    expect(after.locate(before, 'page:p/stack:1/text:1')).to eq('page:p/stack:1/text:0')
  end

  def node(type, cid, children = [], **props)
    Lich::WebUI::Component.new(type: type, cid: cid, props: props, children: children)
  end

  def row(cid, *parts)
    node(:stack, cid, parts.each_with_index.map { |(type, value), index| node(type, "#{cid}/#{type}:#{index}", **(type == :text ? { content: value } : { label: value })) })
  end

  def page(*children) = node(:page, 'page:p', children)

  # page > stack > rows of a text and a Remove; +above+ adds a status line first.
  def nested(names, above: false)
    holder = "page:p/stack:#{above ? 1 : 0}"
    rows = names.each_with_index.map { |name, index| row("#{holder}/stack:#{index}", [:text, name], [:button, 'Remove']) }
    page(*(above ? [node(:text, 'page:p/text:0', content: 'Saved')] : []), node(:stack, holder, rows))
  end

  it 'follows rows with different text below a container when the container moves' do
    before = identities(nested(%w[x y]))
    after = identities(nested(%w[x y], above: true))
    expect(after.locate(before, 'page:p/stack:0/stack:0/button:1', strict: true)).to eq('page:p/stack:1/stack:0/button:1')
    expect(after.locate(before, 'page:p/stack:0/stack:1/button:1', strict: true)).to eq('page:p/stack:1/stack:1/button:1')
  end

  it 'keeps a nested form when a status line in the same container changes' do
    form = lambda do |status|
      rows = %w[x y].each_with_index.map { |name, index| row("page:p/stack:0/stack:#{index + 1}", [:text, name], [:text_input, 'Count']) }
      page(node(:stack, 'page:p/stack:0', [node(:text, 'page:p/stack:0/text:0', content: status), *rows]))
    end
    before = identities(form.call('Updated 1'))
    after = identities(form.call('Updated 2'))
    expect(after.locate(before, 'page:p/stack:0/stack:1/text_input:1')).to eq('page:p/stack:0/stack:1/text_input:1')
    expect(after.locate(before, 'page:p/stack:0/stack:2/text_input:1')).to eq('page:p/stack:0/stack:2/text_input:1')
  end

  it 'follows a row into its new place when a different row is inserted before it' do
    before = identities(page(row('page:p/stack:0', [:button, 'Remove'], [:text, 'X'])))
    after = identities(page(row('page:p/stack:0', [:button, 'Remove'], [:text, 'Y']), row('page:p/stack:1', [:button, 'Remove'], [:text, 'X'])))
    expect(after.locate(before, 'page:p/stack:0/button:0', strict: true)).to eq('page:p/stack:1/button:0')
  end

  it 'refuses the place of a removed look-alike to a different row appended after it' do
    before = identities(page(row('page:p/stack:0', [:button, 'Remove'], [:text, 'A']), row('page:p/stack:1', [:button, 'Remove'], [:text, 'A'])))
    after = identities(page(row('page:p/stack:0', [:button, 'Remove'], [:text, 'A']), row('page:p/stack:1', [:button, 'Remove'], [:text, 'B'])))
    expect(after.locate(before, 'page:p/stack:1/button:0')).to be_nil
  end

  it 'refuses rows that trade places, since nothing says which one stayed (lists that reorder take keys)' do
    before = identities(page(row('page:p/stack:0', [:text, 'A'], [:button, 'Remove']), row('page:p/stack:1', [:text, 'B'], [:button, 'Remove'])))
    after = identities(page(row('page:p/stack:0', [:text, 'B'], [:button, 'Remove']), row('page:p/stack:1', [:text, 'A'], [:button, 'Remove'])))
    expect(after.locate(before, 'page:p/stack:0/button:1')).to be_nil
    expect(after.locate(before, 'page:p/stack:1/button:1')).to be_nil
  end

  it 'never pairs a keyed control with one whose key changed, even alone in its place' do
    menu = ->(key) { page(node(:group, "page:p/group:#{key}", [node(:button, "page:p/group:#{key}/button:0", label: 'Action')], key: key, label: nil)) }
    before = identities(menu.call('actions'))
    after = identities(menu.call('others'))
    expect(after.locate(before, 'page:p/group:actions')).to be_nil
    expect(after.locate(before, 'page:p/group:actions/button:0')).to be_nil
  end

  it 'follows a keyed row wherever its key moves, a swap or a rotation' do
    rows = ->(*keys) { page(*keys.map { |key| node(:stack, "page:p/stack:#{key}", [node(:text, "page:p/stack:#{key}/text:0", content: key), node(:button, "page:p/stack:#{key}/button:1", label: 'Delete')], key: key) }) }
    expect(identities(rows.call('b', 'a')).locate(identities(rows.call('a', 'b')), 'page:p/stack:a/button:1', strict: true)).to eq('page:p/stack:a/button:1')
    expect(identities(rows.call('b', 'c', 'a')).locate(identities(rows.call('a', 'b', 'c')), 'page:p/stack:a/button:1', strict: true)).to eq('page:p/stack:a/button:1')
  end

  it 'never pairs an unkeyed row that moved with the row that took its old place' do
    rows = ->(*names) { page(*names.each_with_index.map { |name, index| row("page:p/stack:#{index}", [:text, name], [:button, 'Delete']) }) }
    before = identities(rows.call('A', 'B', 'C'))
    expect(identities(rows.call('X', 'B', 'C', 'A')).locate(before, 'page:p/stack:0/button:1')).to be_nil
    # The documented limit: a row replaced in place, its content gone everywhere.
    expect(identities(rows.call('X', 'B', 'C')).locate(before, 'page:p/stack:0/button:1')).to eq('page:p/stack:0/button:1')
  end

  it 'pairs a changed container with its only look-alike kind when a sibling is inserted beside it' do
    form = ->(banner, count) { page(*(banner ? [node(:text, 'page:p/text:0', content: 'Banner')] : []), row("page:p/stack:#{banner ? 1 : 0}", [:text, "Updated #{count}"], [:text_input, 'Name'])) }
    expect(identities(form.call(true, 2)).locate(identities(form.call(false, 1)), 'page:p/stack:0/text_input:1')).to eq('page:p/stack:1/text_input:1')
    # Two containers of the same kind changed: which is which is not known.
    two = ->(banner, count) { page(*(banner ? [node(:text, 'page:p/text:0', content: 'Banner')] : []), row("page:p/stack:#{banner ? 1 : 0}", [:text, "A #{count}"]), row("page:p/stack:#{banner ? 2 : 1}", [:text, "B #{count}"], [:text_input, 'Name'])) }
    expect(identities(two.call(true, 2)).locate(identities(two.call(false, 1)), 'page:p/stack:1/text_input:1')).to be_nil
  end

  it 'pairs by kind for values only: a stale event never follows a replaced row when a sibling is inserted beside it' do
    panel = ->(saved, name) { page(*(saved ? [node(:text, 'page:p/text:0', content: 'Saved')] : []), row("page:p/stack:#{saved ? 1 : 0}", [:text, name], [:button, 'Delete'])) }
    before = identities(panel.call(false, 'A'))
    after = identities(panel.call(true, 'X'))
    expect(after.locate(before, 'page:p/stack:0/button:1', strict: true)).to be_nil
    expect(after.locate(before, 'page:p/stack:0/button:1')).to eq('page:p/stack:1/button:1')
  end

  it 'keeps a keyed control when only its label changes' do
    before = identities(page(node(:text_input, 'page:p/search', key: 'search', label: 'Search 4 items')))
    after = identities(page(node(:text_input, 'page:p/search', key: 'search', label: 'Search 5 items')))
    expect(after.locate(before, 'page:p/search')).to eq('page:p/search')
  end

  # Flat rows of a text and, on the selected row only, a Delete. A per-row
  # action takes its row from the line before it, so it must never move to
  # another row's line.
  def flat(names, selected)
    children = []
    names.each do |name|
      children << node(:text, "page:p/text:#{children.length}", content: name)
      children << node(:button, "page:p/button:#{children.length}", label: 'Delete') if name == selected
    end
    page(*children)
  end

  {
    'the selection moves to the next row'               => [%w[A B C], 'A', %w[A B C], 'B'],
    'the first row is deleted and the next selected'    => [%w[A B C], 'A', %w[B C], 'B'],
    'the last row is deleted and the previous selected' => [%w[A B], 'B', %w[A], 'A'],
  }.each do |change, (names, selected, later_names, later_selected)|
    it "refuses a stale press on a per-row Delete when #{change}" do
      before = identities(flat(names, selected))
      after = identities(flat(later_names, later_selected))
      delete = before.children_by_cid['page:p'].find { |cid| cid.include?('button') }
      expect(after.locate(before, delete, strict: true)).to be_nil
    end
  end

  it 'follows a quick second press in a list of rows once the first press removed the row before it' do
    rows = ->(names, keyed) { page(*names.each_with_index.map { |name, index| keyed ? node(:stack, "page:p/stack:#{name}", [node(:text, "page:p/stack:#{name}/text:0", content: name), node(:button, "page:p/stack:#{name}/button:1", label: 'Delete')], key: name) : row("page:p/stack:#{index}", [:text, name], [:button, 'Delete']) }) }
    expect(identities(rows.call(%w[B C], false)).locate(identities(rows.call(%w[A B C], false)), 'page:p/stack:1/button:1', strict: true)).to eq('page:p/stack:0/button:1')
    expect(identities(rows.call(%w[B C], true)).locate(identities(rows.call(%w[A B C], true)), 'page:p/stack:B/button:1', strict: true)).to eq('page:p/stack:B/button:1')
  end

  it 'follows a keyed button whose keyed neighbour was removed, since its key tells it apart' do
    buttons = ->(*keys) { page(*keys.map { |key| node(:button, "page:p/button:#{key}", label: 'Delete', key: key) }) }
    expect(identities(buttons.call('a', 'c')).locate(identities(buttons.call('a', 'b', 'c')), 'page:p/button:c', strict: true)).to eq('page:p/button:c')
  end

  it 'follows a press when a line next to it is removed and nothing of its kind moves up' do
    saved = identities(page(node(:button, 'page:p/button:0', label: 'Save'), node(:text, 'page:p/text:1', content: 'Saved.')))
    plain = identities(page(node(:button, 'page:p/button:0', label: 'Save')))
    expect(plain.locate(saved, 'page:p/button:0', strict: true)).to eq('page:p/button:0')
    options = identities(page(node(:checkbox, 'page:p/checkbox:0', label: 'Advanced'), node(:text, 'page:p/text:1', content: 'Advanced options'), node(:button, 'page:p/button:2', label: 'Close')))
    closed = identities(page(node(:checkbox, 'page:p/checkbox:0', label: 'Advanced'), node(:button, 'page:p/button:1', label: 'Close')))
    expect(closed.locate(options, 'page:p/checkbox:0', strict: true)).to eq('page:p/checkbox:0')
  end

  it 'refuses a stale press on a Delete wrapped on its own once the row text before the wrapper is gone' do
    wrapped = ->(*names) { page(*names.each_with_index.map { |name, index| node(:text, "page:p/text:#{index}", content: name) }, node(:stack, "page:p/stack:#{names.length}", [node(:button, "page:p/stack:#{names.length}/button:0", label: 'Delete')])) }
    expect(identities(wrapped.call('A')).locate(identities(wrapped.call('A', 'B')), 'page:p/stack:2/button:0', strict: true)).to be_nil
  end

  it 'refuses a stale press on a Delete placed before its row text once that row is gone' do
    before = identities(page(node(:button, 'page:p/button:0', label: 'Delete'), node(:text, 'page:p/text:1', content: 'A'), node(:text, 'page:p/text:2', content: 'B')))
    after = identities(page(node(:button, 'page:p/button:0', label: 'Delete'), node(:text, 'page:p/text:1', content: 'B')))
    expect(after.locate(before, 'page:p/button:0', strict: true)).to be_nil
  end

  it 'follows a press past a status line inserted or changed above it, and past a disabled look-alike appended after it' do
    profile = ->(*extra, before: []) { page(*before, node(:text, "page:p/text:#{before.length}", content: 'Profile'), node(:button, "page:p/button:#{before.length + 1}", label: 'Save'), *extra) }
    origin = identities(profile.call)
    status = identities(profile.call(before: [node(:text, 'page:p/text:0', content: 'Saved')]))
    disabled = identities(profile.call(node(:button, 'page:p/button:2', label: 'Save', disabled: true)))
    expect(status.locate(origin, 'page:p/button:1', strict: true)).to eq('page:p/button:2')
    expect(disabled.locate(origin, 'page:p/button:1', strict: true)).to eq('page:p/button:1')
  end
end
