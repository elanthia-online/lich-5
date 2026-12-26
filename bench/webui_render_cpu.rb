# frozen_string_literal: true

# Standalone benchmark for the CPU cost of one WebUI page refresh; never loaded
# by the regular suite. It builds a synthetic dashboard shaped like a busy
# script status window (19 composites with 589 layers of every kind, 133 image
# layers over 54 distinct served files, a 200-line log and a few controls),
# then times Runtime#refresh with no viewer attached, which is the work a
# script's thread pays on every page.set/refresh before anything is sent.
#
#   bundle exec ruby bench/webui_render_cpu.rb
#   REFRESHES=100 bundle exec ruby bench/webui_render_cpu.rb
#
# Reports thread CPU per refresh of the unchanged page and of the page with one
# new log line per refresh, the exceptions raised inside one refresh (each
# refused union variant raises one), and File.realpath calls per refresh
# (resolving a served image source costs one).
require 'tmpdir'
require 'fileutils'
require_relative '../lib/webui'

module Lich
  # Route WebUI diagnostics to the terminal; this benchmark has no game session.
  # @param message [String] diagnostic text
  # @return [void]
  def self.log(message) = warn(message)
end

REFRESHES = Integer(ENV.fetch('REFRESHES', 40))
FILES = 54
PNG = ['89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c4890000000d4944415478da63f8ffff3f0005fe02fea7d6a5bc0000000049454e44ae426082'].pack('H*')

def layers_for(index, sources)
  images = Array.new(7) do |slot|
    { kind: 'image', src: sources[((index * 7) + slot) % FILES], x: slot * 18, y: 0, w: 16, h: 16, opacity: 0.9 }
  end
  labels = Array.new(10) do |slot|
    { kind: 'label', x: 0, y: 20 + (slot * 12), text: "Row #{slot}: #{index * slot}", tone: slot.even? ? 'neutral' : 'positive', align: 'start' }
  end
  regions = Array.new(6) { |slot| { kind: 'region', key: "r#{index}-#{slot}", x1: slot * 20, y1: 0, x2: (slot * 20) + 18, y2: 18, activates: true } }
  rectangles = Array.new(4) do |slot|
    { kind: 'rectangle', mode: slot.even? ? 'fill' : 'stroke', x: slot * 30, y: 150, w: 28, h: 10, color: { r: 40, g: 80, b: 120, a: 0.8 } }
  end
  bars = Array.new(2) { |slot| { kind: 'bar', x: 0, y: 170 + (slot * 8), w: 120, h: 6, value: (index % 10) / 10.0, tone: 'caution' } }
  markers = Array.new(2) { |slot| { kind: 'marker', x: 60 + slot, y: 60, shape: slot.zero? ? 'ring' : 'cross', w: 8, h: 8, color: { r: 255, g: 255, b: 0, a: 1.0 } } }
  images + labels + regions + rectangles + bars + markers
end

Dir.mktmpdir('webui-render-cpu') do |root|
  icons = File.join(root, 'icons')
  FileUtils.mkdir_p(icons)
  FILES.times { |index| File.binwrite(File.join(icons, "icon#{index}.png"), PNG) }
  owner = Object.new
  files = Lich::WebUI::FileService.new(application_roots: [root])
  files.register('bench', icons, owner: owner)
  sources = Array.new(FILES) { |index| "/files/bench/icon#{index}.png" }
  registry = Lich::WebUI::Registry.new
  runtime = Lich::WebUI::Runtime.new(registry: registry, file_service: files)
  log_lines = Array.new(200) { |index| "Line #{index}: something happened to someone somewhere." }
  page = registry.register(Lich::WebUI::Page.new(owner: owner, id: 'bench', title: 'Bench') do |ui|
    ui.stack(gap: 4) do
      ui.text(content: 'Status')
      ui.progress(value: 0.4, label: 'Health')
      ui.progress(value: 0.9, label: 'Mana')
      ui.button(label: 'Refresh', key: 'refresh')
      ui.text_input(key: 'filter', label: 'Filter', value: '')
      ui.toggle(key: 'follow', label: 'Follow', checked: true)
      ui.grid(cols: 2) do
        19.times { |index| ui.composite(width: 200, height: 190, layers: layers_for(index, sources), key: "panel#{index}") }
      end
      ui.log(lines: log_lines, max_lines: 500)
    end
  end)

  realpaths = 0
  counter = Module.new { define_method(:realpath) { |*args| (realpaths += 1) && super(*args) } }
  File.singleton_class.prepend(counter)
  3.times { runtime.refresh(page) }

  raised = 0
  trace = TracePoint.new(:raise) { raised += 1 }
  realpaths = 0
  trace.enable { runtime.refresh(page) }
  realpaths_per_refresh = realpaths

  cpu = -> { Process.clock_gettime(Process::CLOCK_THREAD_CPUTIME_ID) }
  started = cpu.call
  REFRESHES.times { runtime.refresh(page) }
  per_refresh = (cpu.call - started) / REFRESHES

  # The common case for a status window: one new log line, the rest unchanged.
  started = cpu.call
  REFRESHES.times do |index|
    log_lines.shift
    log_lines << "New line #{index}: something else happened."
    runtime.refresh(page)
  end
  per_changed_refresh = (cpu.call - started) / REFRESHES

  layers = page.last_render.tree.each.sum { |component| component.type == :composite ? component.props[:layers].length : 0 }
  puts format('%d components, %d layers, %d image layers', page.last_render.tree.each.count, layers, 19 * 7)
  puts format('%.1f ms CPU per refresh (%d refreshes)', per_refresh * 1000, REFRESHES)
  puts format('%.1f ms CPU per refresh with one new log line (%d refreshes)', per_changed_refresh * 1000, REFRESHES)
  puts format('%d exceptions raised in one refresh', raised)
  puts format('%d File.realpath calls in one refresh', realpaths_per_refresh)
end
