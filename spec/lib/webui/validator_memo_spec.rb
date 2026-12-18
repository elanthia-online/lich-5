# frozen_string_literal: true

require_relative '../../spec_helper'
require 'webui'

# A validator remembers, per component id, the props it last accepted, so a page
# that re-renders with mostly unchanged components skips checking them again.
# These examples hold a remembered answer to the answer a fresh validator gives.
RSpec.describe Lich::WebUI::Validator, 'component memo' do
  subject(:validator) { described_class.new }

  let(:cid) { 'root/composite:panel' }
  let(:layers) do
    [
      { kind: 'label', x: 0, y: 0, text: 'Health', tone: 'positive' },
      { kind: 'bar', x: 0, y: 12, w: 40, h: 4, value: 0.5 },
      { kind: 'region', key: 'r1', x1: 0, y1: 0, x2: 10, y2: 10, activates: true },
    ]
  end
  let(:props) { { width: 100, height: 40, layers: layers } }

  def validate(type, value, with: validator, id: cid)
    with.validate_component!(type, value, owner: 'spec-owner', page_id: 'spec-page', cid: id)
  end

  def fresh(type, value, id: cid)
    validate(type, value, with: described_class.new, id: id)
  end

  # Counts full checks by wrapping the private validate_properties.
  def counting(target)
    count = 0
    original = target.method(:validate_properties)
    target.define_singleton_method(:validate_properties) do |*args|
      count += 1
      original.call(*args)
    end
    -> { count }
  end

  def deep_snapshot(value)
    case value
    when Hash then value.to_h { |key, child| [deep_snapshot(key), deep_snapshot(child)] }.merge(__class: value.class, __frozen: value.frozen?)
    when Array then [value.class, value.frozen?, *value.map { |child| deep_snapshot(child) }]
    when String then [value.class, value.encoding, value.frozen?, value]
    when Float then [Float, value, (1.0 / value).negative?]
    else [value.class, value]
    end
  end

  it 'returns the earlier result for the same props without checking them again' do
    checks = counting(validator)
    first = validate(:composite, props)
    second = validate(:composite, Marshal.load(Marshal.dump(props)))

    expect(second).to equal(first)
    expect(checks.call).to eq(1)
    expect(deep_snapshot(second)).to eq(deep_snapshot(fresh(:composite, props)))
  end

  it 'gives remembered results equal to a fresh check for a page of every common type' do
    samples = {
      text: { content: 'Hello' }, button: { label: 'Go' }, progress: { value: 0.4, label: 'Mana' },
      text_input: { value: 'abc', label: 'Filter' }, toggle: { label: 'Follow', checked: true },
      textarea: { value: "one\ntwo" }, log: { lines: %w[a b], max_lines: 5 },
      select: { label: 'Pick', options: [{ value: 'a', label: 'A' }], value: 'a' },
      grid: { cols: 2 }, image: { src: '' }, composite: props
    }
    samples.each do |type, value|
      id = "root/#{type}:0"
      validate(type, value, id: id)
      expect(deep_snapshot(validate(type, value, id: id))).to eq(deep_snapshot(fresh(type, value, id: id))), type.to_s
    end
  end

  it 'checks props again after they were changed in place' do
    checks = counting(validator)
    validate(:composite, props)
    layers.first[:text] = 'Mana'

    expect(validate(:composite, props)[:layers].first[:text]).to eq('Mana')
    layers.first[:tone] = 'not-a-tone'
    expect { validate(:composite, props) }.to raise_error(Lich::WebUI::SchemaViolationError, /tone/)
    expect(checks.call).to eq(3)
  end

  it 'never remembers a refusal' do
    bad = props.merge(width: 'wide')
    checks = counting(validator)

    2.times { expect { validate(:composite, bad) }.to raise_error(Lich::WebUI::SchemaViolationError) }
    validate(:composite, props)
    expect { validate(:composite, bad) }.to raise_error(Lich::WebUI::SchemaViolationError)
    expect(checks.call).to eq(4)
  end

  # Each pair is eql? in Ruby but may validate to a different result.
  [
    ['an Integer and a Float', { value: 1 }, { value: 1.0 }],
    ['a Symbol and a String enum', { value: 0.5, label: 'A', tone: :caution }, { value: 0.5, label: 'A', tone: 'caution' }],
    ['0.0 and -0.0', { value: 0.0 }, { value: -0.0 }],
    ['-0.0 and 0.0', { value: -0.0 }, { value: 0.0 }],
    ['UTF-8 and binary ASCII text', { value: 0.5, label: 'Mana' }, { value: 0.5, label: 'Mana'.b }],
    ['String and a String subclass', { value: 0.5, label: 'Mana' }, { value: 0.5, label: Class.new(String).new('Mana') }],
    ['Hash and a compare_by_identity Hash', { value: 0.5 }, { value: 0.5 }.compare_by_identity],
  ].each do |name, earlier, later|
    it "tells #{name} apart" do
      validate(:progress, earlier)
      result = begin
        deep_snapshot(validate(:progress, later))
      rescue Lich::WebUI::Error => e
        [e.class, e.message]
      end
      expected = begin
        deep_snapshot(fresh(:progress, later))
      rescue Lich::WebUI::Error => e
        [e.class, e.message]
      end

      expect(result).to eq(expected)
    end
  end

  it 'keeps two prop sets per component id, as a shared-value override needs' do
    checks = counting(validator)
    other = props.merge(width: 120)
    third = props.merge(width: 140)
    3.times do
      validate(:composite, props)
      validate(:composite, other)
    end
    expect(checks.call).to eq(2)

    validate(:composite, third)
    validate(:composite, other)
    validate(:composite, props)
    expect(checks.call).to eq(4)
  end

  it 'keeps unchanged built props while a shared-value override changes every render' do
    checks = counting(validator)
    built = { value: 0.0, label: 'Mana' }
    per_render = (1..8).map do |tick|
      before = checks.call
      validate(:progress, built, id: 'root/progress:mana')
      validate(:progress, built.merge(value: tick / 10.0), id: 'root/progress:mana')
      checks.call - before
    end

    # The first render checks both; after that only the new merged props.
    expect(per_render).to eq([2, 1, 1, 1, 1, 1, 1, 1])
  end

  it 'stops copying props that change every render, and remembers them again once they settle' do
    copies = 0
    original = validator.method(:memo_copy)
    validator.define_singleton_method(:memo_copy) do |value|
      copies += 1 if value.equal?(@spec_top)
      original.call(value)
    end
    check = lambda do |value|
      validator.instance_variable_set(:@spec_top, value)
      validate(:log, value, id: 'root/log:feed')
    end
    changing = (1..40).map { |tick| { lines: ["line #{tick}"], max_lines: 5 } }
    changing.each { |value| expect(deep_snapshot(check.call(value))).to eq(deep_snapshot(fresh(:log, value))) }

    # The first few misses each keep a copy; after that only the first three
    # of every sixteen do (misses 16 to 18 and 32 to 34 here).
    expect(copies).to eq(1 + (described_class::MEMO_COLD_AFTER - 1) + 6)

    # Settled, the props are found again within one retry round and stay found.
    checks = counting(validator)
    steady = { lines: ['steady'], max_lines: 5 }
    results = Array.new(2 * described_class::MEMO_RETRY) { check.call(steady) }
    expect(checks.call).to be <= described_class::MEMO_RETRY + 1
    expect(results.last).to equal(results[-2])
    before = checks.call
    3.times { check.call(steady) }
    expect(checks.call).to eq(before)
    expect(deep_snapshot(results.last)).to eq(deep_snapshot(fresh(:log, steady)))
  end

  it 'finds both prop sets of an overridden component again after it went cold' do
    checks = counting(validator)
    render = lambda do |built, value|
      before = checks.call
      validate(:progress, built, id: 'root/progress:mana')
      validate(:progress, built.merge(value: value), id: 'root/progress:mana')
      checks.call - before
    end
    # The built label and the override both change for a while: every check misses.
    6.times { |tick| expect(render.call({ value: 0.0, label: "Mana #{tick}" }, (tick + 1) / 10.0)).to eq(2) }

    # The label settles and the override keeps changing: one check a render,
    # the changing one, once a retry round has come round.
    steady = { value: 0.0, label: 'Mana' }
    changing = (1..40).map { |tick| render.call(steady, tick / 100.0) }
    expect(changing.last(20)).to all(eq(1))

    # The override settles too: nothing is checked.
    settled = Array.new(40) { render.call(steady, 0.5) }
    expect(settled.last(20)).to all(eq(0))
  end

  it 'checks again when the same id arrives with another type' do
    checks = counting(validator)
    validate(:stack, {}, id: 'root/x')
    expect(validate(:scroll, {}, id: 'root/x')).to eq(fresh(:scroll, {}, id: 'root/x'))
    expect(checks.call).to eq(2)
  end

  it 'keeps no copy of password or sensitive input props' do
    checks = counting(validator)
    2.times do
      validate(:password_input, { label: 'Password' }, id: 'root/password_input:0')
      validate(:text_input, { value: 'secret', sensitive: true }, id: 'root/text_input:0')
    end

    expect(checks.call).to eq(4)
    expect(validator.instance_variable_get(:@memo)).to be_empty
  end

  it 'keeps nothing for props holding other objects or without a component id' do
    checks = counting(validator)
    stringish = Object.new
    2.times do
      expect { validate(:text, { content: stringish }) }.to raise_error(Lich::WebUI::SchemaViolationError)
      validate(:progress, { value: Rational(1, 2) }, id: 'root/progress:0')
      validate(:text, { content: 'a' }, id: nil)
    end

    expect(checks.call).to eq(6)
    expect(validator.instance_variable_get(:@memo)).to be_empty
  end

  it 'forgets every id once the limit is reached' do
    stub_const("#{described_class}::MEMO_LIMIT", 3)
    checks = counting(validator)
    4.times { |index| validate(:text, { content: 'a' }, id: "root/text:#{index}") }
    expect(validator.instance_variable_get(:@memo).keys).to eq(['root/text:3'])

    validate(:text, { content: 'a' }, id: 'root/text:0')
    validate(:text, { content: 'a' }, id: 'root/text:3')
    expect(checks.call).to eq(5)
  end

  it 'gives every thread the same answer for one id' do
    variants = Array.new(4) { |index| props.merge(width: 100 + index) }
    results = Array.new(6) do |index|
      Thread.new { Array.new(50) { |round| validate(:composite, variants[(index + round) % 4])[:width] } }
    end.map(&:value)

    results.each_with_index do |widths, index|
      expect(widths).to eq(Array.new(50) { |round| 100 + ((index + round) % 4) })
    end
  end

  it 'lets a page re-render check only the components that changed' do
    lines = %w[one two]
    layer_list = layers
    validator_for_page = described_class.new
    page = Lich::WebUI::Page.new(owner: Object.new, id: 'memo', title: 'Memo', validator: validator_for_page) do |ui|
      ui.stack do
        ui.composite(width: 100, height: 40, layers: layer_list)
        ui.log(lines: lines, max_lines: 10)
      end
    end
    first = page.render.tree.to_h
    checks = counting(validator_for_page)
    expect(page.render.tree.to_h).to eq(first)
    expect(checks.call).to eq(0)

    lines << 'three'
    expect(page.render.tree.each.find { |component| component.type == :log }.props[:lines]).to eq(%w[one two three])
    expect(checks.call).to eq(1)
  end

  def defaults(shape, found = [])
    case shape[:kind]
    when :record
      shape[:fields].each_value do |definition|
        found << definition[:default] if definition.key?(:default)
        defaults(definition[:shape], found)
      end
    when :array then defaults(shape[:items], found)
    when :union then shape[:variants].each { |variant| defaults(variant, found) }
    end
    found
  end

  # A cell map keeps its authored keys as strings, in order, so two Hashes that
  # are == can validate differently.
  {
    'the same keys in another order'             => [{ 'a' => '1', 'b' => '2' }, { 'b' => '2', 'a' => '1' }],
    'a symbol and a string naming one column'    => [{ :a => 'one', 'a' => 'two' }, { 'a' => 'two', :a => 'one' }],
    'a key in another encoding'                  => [{ 'a' => '1' }, { 'a'.encode('US-ASCII') => '1' }],
    'a symbol key where a string was remembered' => [{ 'a' => '1' }, { a: '1' }],
  }.each do |title, (first, second)|
    it "checks a cell map again for #{title}" do
      table = lambda do |cells|
        { columns: [{ key: 'a', label: 'A' }, { key: 'b', label: 'B' }], rows: [{ key: 'row', cells: cells }] }
      end
      checks = counting(validator)
      validate(:table, table.call(first), id: 'root/table:t')
      again = validate(:table, table.call(second), id: 'root/table:t')

      expect(checks.call).to eq(2)
      expect(deep_snapshot(again)).to eq(deep_snapshot(fresh(:table, table.call(second), id: 'root/table:t')))
      expect(again[:rows].first[:cells].to_a).to eq(fresh(:table, table.call(second))[:rows].first[:cells].to_a)
    end
  end

  it 'shares results only because every contract default is immutable' do
    found = Lich::WebUI::Contract::TYPES.flat_map do |type|
      defaults({ kind: :record, fields: Lich::WebUI::Contract.schema(type).fetch(:properties) })
    end

    expect(found).not_to be_empty
    expect(found.reject { |value| value.frozen? && !value.is_a?(Hash) && !value.is_a?(Array) }).to eq([])
  end
end
