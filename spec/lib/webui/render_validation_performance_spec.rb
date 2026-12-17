# frozen_string_literal: true

require_relative '../../spec_helper'
require 'webui'

# The render path skips work whose answer is already known: union variants that
# cannot match, a second validation of props TreeBuilder already validated, and
# repeated resolution of one image source within a render. These examples hold
# the faster path to the results and errors of the exhaustive one.
RSpec.describe 'WebUI render validation fast paths' do
  # Tries every union variant in order, as validate_union did before candidates were filtered.
  let(:exhaustive_validator_class) do
    Class.new(Lich::WebUI::Validator) do
      private

      def union_candidate?(_shape, _value) = true
    end
  end

  # Validates every component again after shared values are applied, as Page#render did before.
  let(:revalidating_page_class) do
    Class.new(Lich::WebUI::Page) do
      private

      def apply_component_values(component, overrides, builder)
        props = component.props.merge(overrides.fetch(component.cid, {}))
        validated = @validator.validate_component!(
          component.type, props, owner: owner_label, page_id: id, cid: component.cid
        )
        Lich::WebUI::Component.new(
          type: component.type, cid: component.cid, props: validated,
          children: component.children.map { |child| apply_component_values(child, overrides, builder) },
          slot: component.slot, placement: component.placement
        )
      end
    end
  end

  let(:context) { Lich::WebUI::Validator::Context.new('spec-owner', 'spec-page', 'spec:cid') }

  def sample(shape, depth = 0)
    return nil if depth > 6

    case shape[:kind]
    when :string then shape[:pattern] ? 'a' : 'text'
    when :integer then shape[:min]&.positive? ? shape[:min] : 0
    when :number then shape[:min]&.positive? ? shape[:min].to_f : 0.0
    when :boolean then true
    when :enum then shape[:values].first
    when :array then Array.new(shape[:min].to_i) { sample(shape[:items], depth + 1) }
    when :record
      shape[:fields].each_with_object({}) do |(name, definition), sampled|
        sampled[name] = sample(definition[:shape], depth + 1) if definition[:required]
      end
    when :union then sample(shape[:variants].first, depth + 1)
    end
  end

  # Valid samples of every variant plus broken copies: other Ruby types, string keys,
  # Symbol enums, extra, missing, nil and out-of-enum fields, and duplicate keys.
  def union_inputs(union)
    inputs = [sample(union), nil, 1, 1.5, 'x', :x, true, [], {}, [1]]
    union[:variants].each do |variant|
      valid = sample(variant)
      inputs << valid
      next unless valid.is_a?(Hash)

      inputs << valid.transform_keys(&:to_s)
      inputs << valid.transform_values { |field| field.is_a?(String) ? field.to_sym : field }
      inputs << valid.merge(unexpected: 1)
      valid.each_key do |name|
        inputs << valid.except(name)
        inputs << valid.merge(name => 'no-such-value')
        inputs << valid.merge(name => nil)
      end
      inputs << valid.merge(valid.keys.first.to_s => valid.values.first) unless valid.empty?
    end
    inputs
  end

  def contract_unions
    unions = []
    walk = lambda do |shape|
      next unless shape.is_a?(Hash)

      case shape[:kind]
      when :union
        unions << shape
        shape[:variants].each { |variant| walk.call(variant) }
      when :array then walk.call(shape[:items])
      when :record then shape[:fields].each_value { |definition| walk.call(definition[:shape]) }
      end
    end
    Lich::WebUI::Contract::TYPES.each do |type|
      schema = Lich::WebUI::Contract.schema(type)
      schema[:properties].each_value { |definition| walk.call(definition[:shape]) }
      schema.fetch(:events, {}).each_value { |event| walk.call(event[:payload]) if event.is_a?(Hash) }
    end
    unions.uniq(&:object_id)
  end

  def outcome(validator, shape, value)
    [:accepted, validator.send(:validate_shape, shape, value, context, 'field')]
  rescue Lich::WebUI::Error => e
    [e.class, e.message, e.field]
  end

  describe 'union variant filtering' do
    it 'gives every contract union the same value or refusal as trying every variant' do
      fast = Lich::WebUI::Validator.new
      exhaustive = exhaustive_validator_class.new
      unions = contract_unions
      compared = 0
      differences = unions.flat_map do |union|
        union_inputs(union).filter_map do |value|
          compared += 1
          expected = outcome(exhaustive, union, value)
          actual = outcome(fast, union, value)
          [value, expected, actual] unless actual == expected
        end
      end

      expect(unions.length).to be > 20
      expect(compared).to be > 500
      expect(differences).to be_empty
    end

    # No contract union has variants that accept the same value today, so the cases
    # above cannot show which of several accepting variants wins. These can.
    it 'returns the first accepting variant when several variants accept a value' do
      contract = Lich::WebUI::Contract
      tagged = ->(*kinds, **fields) { contract.record(kind: contract.property(contract.enum(*kinds), required: true), **fields) }
      unions = [
        contract.union(contract.integer(min: 0, max: 9), contract.number(min: 0, max: 99), contract.string(:short_text)),
        contract.union(contract.enum(:a, :b), contract.string(:short_text), contract.enum(:a, :c)),
        contract.union(contract::BOOL, contract.enum(:yes), contract.array(contract::BOOL, max: 2)),
        contract.union(
          tagged.call(:dot, size: contract.property(contract.integer(min: 0, max: 5), default: 1)),
          contract.record(kind: contract.property(contract.enum(:dot, :box)), size: contract.property(contract.number(min: 0, max: 50))),
          tagged.call(:dot, :box, size: contract.property(contract.number(min: 0, max: 50), required: true))
        ),
      ]
      values = [0, 5, 12, 12.5, -1, 'x', :a, 'a', :c, 'yes', true, false, [true], [1], nil,
                { kind: :dot }, { 'kind' => 'dot', size: 3 }, { kind: 'dot', size: 7.5 }, { kind: :box, size: 2 },
                { kind: 'box' }, {}, { size: 1 }, { kind: 'dot', 'kind' => 'box' }]
      differences = unions.product(values).filter_map do |union, value|
        expected = outcome(exhaustive_validator_class.new, union, value)
        actual = outcome(Lich::WebUI::Validator.new, union, value)
        [union[:variants].map { |variant| variant[:kind] }, value, expected, actual] unless actual == expected
      end

      expect(differences).to be_empty
      expect(outcome(Lich::WebUI::Validator.new, unions.last, { kind: :box, size: 2 }).last).to eq(kind: 'box', size: 2)
    end

    it 'skips composite layer variants whose kind cannot match without changing the result' do
      record_tries = Class.new(Lich::WebUI::Validator) do
        attr_reader :tries

        private

        def validate_record(shape, value, context, path)
          @tries = (@tries || 0) + 1
          super
        end
      end
      fast = record_tries.new
      exhaustive = Class.new(record_tries) do
        private

        def union_candidate?(_shape, _value) = true
      end.new
      layer = Lich::WebUI::Contract.schema(:composite).dig(:properties, :layers, :shape, :items)
      label = { 'kind' => :label, x: 1, y: 2, text: 'Name' }

      accepted = outcome(fast, layer, label)
      expect(accepted).to eq(outcome(exhaustive, layer, label))
      expect(accepted.last).to include(kind: 'label', text: 'Name', align: 'start')
      expect(fast.tries).to eq(1)
      expect(exhaustive.tries).to eq(5)
    end

    it 'keeps the full refusal message when no variant accepts a layer' do
      layers = [{ kind: 'label', x: 1, y: 2 }]
      refusal = lambda do |validator|
        validator.validate_component!(:composite, { width: 10, height: 10, layers: layers },
                                      owner: 'spec-owner', page_id: 'spec-page', cid: 'spec:cid')
      rescue Lich::WebUI::SchemaViolationError => e
        e.message
      end
      expected = refusal.call(exhaustive_validator_class.new)

      expect(expected).to include('matches no permitted shape', 'must be one of rectangle', 'missing required field text')
      expect(refusal.call(Lich::WebUI::Validator.new)).to eq(expected)
    end

    it 'does not read a record field through a Hash default proc' do
      lookups = []
      value = Hash.new { |_hash, key| lookups << key && 'image' }.merge!(kind: 'label', x: 0, y: 0, text: 'T')
      layer = Lich::WebUI::Contract.schema(:composite).dig(:properties, :layers, :shape, :items)

      expect(outcome(Lich::WebUI::Validator.new, layer, value)).to eq(outcome(exhaustive_validator_class.new, layer, value))
      expect(lookups).to be_empty
    end
  end

  describe 'single validation of built components' do
    def build_page(page_class, validator: Lich::WebUI::Validator.new, owner: Object.new)
      page_class.new(owner: owner, id: 'equivalence', title: 'Equivalence', validator: validator) do |ui|
        ui.stack(gap: 4) do
          ui.text(content: 'Heading', font_style: :italic)
          ui.text(content: 'x' * 20_000)
          ui.button(label: 'Act', key: 'act')
          ui.text_input(key: 'name', label: 'Name', value: 'ok', max_length: 5)
          ui.checkbox(key: 'on', label: 'On', checked: true)
          ui.toggle(key: 'flag', label: 'Flag', checked: false)
          ui.textarea(key: 'notes', label: 'Notes', value: '')
          ui.log(lines: ['one', 'two'], max_lines: 10)
          ui.grid(cols: 2) { ui.text(content: 'Cell') }
          ui.select(key: 'pick', label: 'Pick', value: 'b', options: [{ value: 'a', label: 'A' }, { value: 'b', label: 'B' }])
          ui.progress(value: 0.3, label: 'Load')
          ui.image(src: '/files/spec/a.png', alt: 'A')
          ui.composite(width: 100, height: 50, layers: [
                         { kind: :rectangle, mode: :fill, x: 0, y: 0, w: 10, h: 10, color: { r: 1, g: 2, b: 3, a: 1.0 } },
                         { 'kind' => 'marker', x: 1, y: 1, shape: :ring, w: 4, h: 4, 'color' => { 'r' => 0, 'g' => 0, 'b' => 0, 'a' => 1 } },
                         { kind: 'image', src: '/files/spec/a.png', x: 0, y: 0, tint: { tone: :positive } },
                         { kind: 'bar', x: 0, y: 20, w: 50, h: 4, value: 0.5, tone: { r: 10, g: 20, b: 30, a: 0.5 } },
                         { kind: :label, x: 0, y: 30, text: 'Label', align: :center },
                         { kind: 'region', key: 'area', x1: 0, y1: 0, x2: 10, y2: 10, activates: true },
                       ])
        end
      end
    end

    it 'renders the same tree as validating every component a second time' do
      fast = build_page(Lich::WebUI::Page).render
      revalidated = build_page(revalidating_page_class).render

      expect(fast.tree.to_h).to eq(revalidated.tree.to_h)
      expect(fast.tree.each.map(&:props)).to all(be_frozen)
      expect(fast.tree.each.count).to be > 10
    end

    it 'validates each component once per render when no shared values apply' do
      validator = Lich::WebUI::Validator.new
      page = build_page(Lich::WebUI::Page, validator: validator)
      allow(validator).to receive(:validate_component!).and_call_original
      components = page.render.tree.each.count

      expect(validator).to have_received(:validate_component!).exactly(components).times
    end

    describe 'replaced draft props' do
      def render_draft(&block)
        Lich::WebUI::Page.new(owner: Object.new, id: 'draft', title: 'Draft', &block).render
      end

      it 'rejects a replacement with the wrong content type' do
        expect { render_draft { text(content: 'x').props = { content: 123 } } }
          .to raise_error(Lich::WebUI::SchemaViolationError, /must be a String/) { |error| expect(error.field).to eq('content') }
      end

      it 'rejects an unknown property merged into validated props' do
        expect do
          render_draft do
            draft = text(content: 'x')
            draft.props = draft.props.merge(onclick: 'x')
          end
        end.to raise_error(Lich::WebUI::UnknownPropertyError, /unknown property :onclick/) { |error| expect(error.field).to eq(:onclick) }
      end

      it 'normalizes string keys and restores defaults' do
        render = render_draft { text(content: 'x').props = { 'content' => 'y' } }
        expect(render.tree.children.first.props).to eq(render_draft { text(content: 'y') }.tree.children.first.props)
      end

      it 'rejects disabling password sensitivity' do
        expect do
          render_draft do
            draft = password_input
            draft.props = draft.props.merge(sensitive: false)
          end
        end.to raise_error(Lich::WebUI::SchemaViolationError, /sensitive must be true/) { |error| expect(error.field).to eq(:sensitive) }
      end

      it 'rejects props validated for another component type' do
        expect { render_draft { text(content: 'x').props = button(label: 'Act').props } }
          .to raise_error(Lich::WebUI::UnknownPropertyError, /unknown property :label/)
      end

      it 'reports focus errors before replacement errors' do
        expect do
          render_draft do
            text(content: 'x').props = { content: 123 }
            focus('missing')
          end
        end.to raise_error(Lich::WebUI::SchemaViolationError, /focus target is unknown/)
      end
    end

    it 'accepts its own output unchanged for every contract component that validates from samples' do
      validator = Lich::WebUI::Validator.new
      checked = Lich::WebUI::Contract::TYPES.filter_map do |type|
        props = sample({ kind: :record, fields: Lich::WebUI::Contract.schema(type)[:properties] })
        first = begin
          validator.validate_component!(type, props, owner: 'spec-owner', page_id: 'spec-page', cid: 'spec:cid')
        rescue Lich::WebUI::Error
          next
        end
        again = validator.validate_component!(type, first, owner: 'spec-owner', page_id: 'spec-page', cid: 'spec:cid')
        [type, again == first]
      end

      expect(checked.length).to be > 20
      expect(checked.reject(&:last)).to be_empty
    end

    # A component without shared values keeps the props of its single validation, so
    # every default must already be in normalized form (enum defaults as Strings).
    it 'keeps every contract default in the form validation would give it' do
      validator = Lich::WebUI::Validator.new
      defaults = []
      walk = lambda do |fields, path|
        fields.each do |name, definition|
          defaults << ["#{path}.#{name}", definition] if definition.key?(:default)
          shapes = [definition[:shape]]
          until shapes.empty?
            shape = shapes.shift
            case shape[:kind]
            when :record then walk.call(shape[:fields], "#{path}.#{name}")
            when :array then shapes << shape[:items]
            when :union then shapes.concat(shape[:variants])
            end
          end
        end
      end
      Lich::WebUI::Contract::TYPES.each { |type| walk.call(Lich::WebUI::Contract.schema(type)[:properties], type) }
      mismatched = defaults.filter_map do |path, definition|
        default = definition[:default]
        normalized = validator.send(:validate_shape, definition[:shape], default, context, path) unless default.nil?
        path unless default.nil? || (normalized == default && normalized.instance_of?(default.class))
      end

      expect(defaults.length).to be > 50
      expect(mismatched).to be_empty
    end

    it 'still validates shared-value overrides with the same refusal' do
      owner = Object.new
      pages = [Lich::WebUI::Page, revalidating_page_class].map { |page_class| build_page(page_class, owner: owner) }
      cid = pages.first.render.tree.each.find { |component| component.type == :text_input }.cid
      refusals = pages.map do |page|
        page.write_shared_value(cid, :value, 123)
        page.render
      rescue Lich::WebUI::SchemaViolationError => e
        [e.message, e.cid, e.field]
      end

      expect(refusals.first).to include(cid, 'value')
      expect(refusals.first).to eq(refusals.last)

      pages.each { |page| page.write_shared_value(cid, :value, 'abc') }
      trees = pages.map { |page| page.render.tree }
      expect(trees.first.each.find { |component| component.cid == cid }.props[:value]).to eq('abc')
      expect(trees.first.to_h).to eq(trees.last.to_h)
    end
  end

  describe 'image source checks during a render' do
    let(:files) do
      Class.new do
        attr_reader :calls
        attr_accessor :served

        def initialize
          @calls = Hash.new(0)
          @served = ['/files/spec/a.png', '/files/spec/b.png']
        end

        def resolve_url(url)
          @calls[url] += 1
          @served.include?(url) ? ['/root/a.png', 'image/png', 'spec'] : nil
        end
      end.new
    end
    let(:owner) { Object.new }
    let(:registry) { Lich::WebUI::Registry.new }
    let(:runtime) { Lich::WebUI::Runtime.new(registry: registry, file_service: files) }

    def image_page(sources)
      registry.register(Lich::WebUI::Page.new(owner: owner, id: 'images', title: 'Images') do |ui|
        ui.stack do
          sources.each_with_index { |source, index| ui.image(src: source, key: "img#{index}") }
          ui.composite(width: 10, height: 10, layers: sources.map { |source| { kind: 'image', src: source, mask: source, x: 0, y: 0 } })
        end
      end)
    end

    it 'resolves each distinct source once per render and again on the next render' do
      page = image_page(['/files/spec/a.png', '/files/spec/b.png', '/files/spec/a.png'])
      runtime.send(:validated_render, page)
      expect(files.calls).to eq('/files/spec/a.png' => 1, '/files/spec/b.png' => 1)

      runtime.send(:validated_render, page)
      expect(files.calls).to eq('/files/spec/a.png' => 2, '/files/spec/b.png' => 2)
    end

    it 'refuses a source removed between renders, naming the first component that uses it' do
      page = image_page(['/files/spec/a.png', '/files/spec/b.png', '/files/spec/b.png'])
      runtime.send(:validated_render, page)
      files.served = ['/files/spec/a.png']

      expect { runtime.send(:validated_render, page) }.to raise_error(Lich::WebUI::Error) { |error|
        expect(error.message).to include('image source is not a registered served file')
        expect(error.cid).to eq(page.last_render.tree.each.find { |component| component.props[:src] == '/files/spec/b.png' }.cid)
        expect(error.field).to eq(:src)
      }
    end
  end
end
