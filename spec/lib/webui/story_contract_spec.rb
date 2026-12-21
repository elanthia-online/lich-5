# frozen_string_literal: true

require_relative '../../spec_helper'
require 'webui/tree_builder'
require 'webui/validator'

RSpec.describe 'WebUI story contract' do
  let(:contract) { Lich::WebUI::Contract }
  let(:validator) { Lich::WebUI::Validator.new }
  let(:context) { { owner: 'story-owner', page_id: 'story-page', cid: 'story' } }
  let(:red) { { r: 255, g: 80, b: 80, a: 1.0 } }

  def validate(props)
    validator.validate_component!(:story, props, **context)
  end

  it 'is advertised as a component type with its link and history events' do
    expect(contract::TYPES).to include(:story)
    schema = contract.schema(:story)
    expect(schema[:children]).to eq(:none)
    expect(schema[:events].keys).to contain_exactly(:link, :history)
    expect(schema[:events][:link]).to include(terminal: true)
    expect(schema[:events][:history]).not_to include(terminal: true)
    expect(contract::ATTRIBUTE_APPLICABILITY[:story]).to eq(%i[key hidden align margin width height])
  end

  it 'fills defaults for a story given only its lines' do
    expect(validate(lines: [])).to include(
      lines: [], serial: 0, max_lines: 2000, split: true, split_at: 0.6, live_lines: 120,
      timestamps: false, keys: true, forward_typing: false, find: true, wrap: 'word'
    )
  end

  it 'accepts plain lines, styled segments, links, line backgrounds and times' do
    lines = [
      'plain line',
      { segments: ['You see ', { text: 'an orc', color: red, bold: true, link: { exist: '1234', noun: 'orc' } }, '.'],
        time: 1_765_800_000 },
      { segments: [{ text: 'go door', italic: true, underline: true, mono: true,
                     link: { command: 'go door', tooltip: 'Go through the door' } }], background: red },
    ]
    props = validate(lines: lines, serial: 10, epoch: 'run-1', floor: 4, max_lines: 3000, split_at: 0.5,
                     live_lines: 40, timestamps: true, forward_typing: true, wrap: :word_char,
                     font_family: 'Fira Code, Consolas, monospace', mono_family: '"Courier New", monospace',
                     font_size: 13, line_height: 1.25, foreground: red, background: red, link_color: red,
                     accent: red, padding: 6, placeholder: 'Nothing yet')
    expect(props[:lines].size).to eq(3)
    expect(props[:lines][1][:segments][1][:link]).to eq(exist: '1234', noun: 'orc')
    expect(props).to include(serial: 10, floor: 4, wrap: 'word_char', mono_family: '"Courier New", monospace')
  end

  {
    'an unknown segment field'              => { lines: [{ segments: [{ text: 'x', colour: { r: 1, g: 1, b: 1, a: 1.0 } }] }] },
    'an unknown link field'                 => { lines: [{ segments: [{ text: 'x', link: { command: 'a', url: 'http://example.test' } }] }] },
    'a segment without text'                => { lines: [{ segments: [{ bold: true }] }] },
    'a line record without segments'        => { lines: [{ time: 1 }] },
    'a line longer than the log line bound' => { lines: ['x' * 4097] },
    'more segments than a collection holds' => { lines: [{ segments: ['x'] * 513 }] },
    'more lines than a log holds'           => { lines: ['x'] * 10_001 },
    'a split share outside 0.15..0.85'      => { lines: [], split_at: 0.99 },
    'a negative serial'                     => { lines: [], serial: -1 },
    'an unknown wrap mode'                  => { lines: [], wrap: :char },
    'a font size outside 6..96'             => { lines: [], font_size: 200 },
  }.each do |description, props|
    it "refuses #{description}" do
      expect { validate(props) }.to raise_error(Lich::WebUI::SchemaViolationError)
    end
  end

  it 'refuses an unknown property and a story without lines' do
    expect { validate(lines: [], follow: true) }.to raise_error(Lich::WebUI::UnknownPropertyError)
    expect { validate({}) }.to raise_error(Lich::WebUI::SchemaViolationError)
  end

  it 'admits link payloads from either button and refuses malformed ones' do
    props = validate(lines: [])
    payload = { button: 'primary', text: 'an orc', exist: '1234', noun: 'orc', x: 10, y: 20, state: 4 }
    expect(validator.validate_event!(:story, :link, payload, props: props, **context)).to include(button: 'primary', noun: 'orc')
    expect(validator.validate_event!(:story, :link, { button: 'secondary', text: 'go door', command: 'go door' },
                                     props: props, **context)).to include(command: 'go door')
    [{ text: 'x' }, { button: 'middle', text: 'x' }, { button: 'primary' }, { button: 'primary', text: 'x', state: 16 }].each do |bad|
      expect { validator.validate_event!(:story, :link, bad, props: props, **context) }
        .to raise_error(Lich::WebUI::SchemaViolationError)
    end
  end

  it 'admits history requests naming the first missing serial' do
    props = validate(lines: [], floor: 0)
    expect(validator.validate_event!(:story, :history, { from: 12 }, props: props, **context)).to eq(from: 12)
    [{}, { from: -1 }, { from: 'twelve' }].each do |bad|
      expect { validator.validate_event!(:story, :history, bad, props: props, **context) }
        .to raise_error(Lich::WebUI::SchemaViolationError)
    end
  end

  it 'builds through the page builder, positioned in an overlay and inside a group with a context menu' do
    builder = Lich::WebUI::TreeBuilder.new(owner: :fixture, page_id: 'story-page', title: 'Story')
    link = proc { |event| event }
    history = proc { |event| event }
    builder.overlay(key: 'board', positioned: true) do
      story(key: 'main', placement: { x: 10, y: 20 }, width: 400, height: 300, lines: ['one', 'two'], serial: 5,
            epoch: 'run-1', floor: 0, on: { link: link, history: history })
      group(key: 'framed', placement: { x: 0, y: 0 }, padding: 0, context_menu: 'story_menu') do
        story(key: 'thoughts', lines: [], placeholder: 'Nothing yet')
      end
    end
    tree = builder.build
    stories = tree.children.first.children
    expect(stories.first.type).to eq(:story)
    expect(stories.first.cid).to end_with('story:main')
    expect(stories.first.props).to include(serial: 5, width: 400, height: 300)
    expect(stories.last.children.first.type).to eq(:story)
  end
end
