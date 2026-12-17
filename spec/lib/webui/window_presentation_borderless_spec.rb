# frozen_string_literal: true

require_relative '../../spec_helper'
require 'webui'

RSpec.describe Lich::WebUI::WindowPresentation::Controller do
  frame_hwnd = 0x1_0000_0050
  content_hwnd = 0x1_0000_0060

  # One owned Chrome frame window (pid 42) and its page child.
  let(:win32) do
    Class.new do
      attr_accessor :owner_pid

      def initialize(frame, content)
        @frame, @content = frame, content
        @owner_pid = 42
      end

      def EnumWindows(callback, _context)
        callback.call(Fiddle::Pointer.new(@frame), 0)
        1
      end

      def IsWindow(*) = 1
      def IsWindowVisible(*) = 1
      def GetWindow(*) = Fiddle::Pointer.new(0)
      def ShowWindow(*) = 1
      def SetWindowPos(*) = 1
      def GetWindowLongW(*) = 0x80
      def SetWindowLongW(*) = 0x80
      def SetLastError(*) = nil
      def GetLastError = 0
      def SetLayeredWindowAttributes(*) = 1

      def GetWindowThreadProcessId(_hwnd, buffer)
        buffer.replace([owner_pid].pack('L'))
        1
      end

      def GetClassNameW(hwnd, buffer, _length)
        name = (hwnd.to_i == @content ? 'Chrome_RenderWidgetHostHWND' : 'Chrome_WidgetWin_1').encode('UTF-16LE')
        buffer[0, name.bytesize] = name
        name.bytesize / 2
      end
    end.new(frame_hwnd, content_hwnd)
  end

  # Region, DPI and DWM calls, recorded in order.
  let(:frame) do
    Class.new do
      attr_accessor :children, :content_top, :fail_region, :fail_child_rect, :fail_dpi, :live_region
      attr_reader :calls

      def initialize(content)
        @content = content
        @children = [content]
        @content_top = 131
        @calls = []
        @regions = {}
      end

      def SetThreadDpiAwarenessContext(context)
        @calls << [:dpi, context.to_i]
        Fiddle::Pointer.new(fail_dpi ? 0 : 0x11)
      end

      def EnumChildWindows(_parent, callback, _context)
        children.each { |child| callback.call(Fiddle::Pointer.new(child), 0) }
        1
      end

      def GetWindowRect(hwnd, buffer)
        return 0 if fail_child_rect && hwnd.to_i == @content

        top = hwnd.to_i == @content ? content_top : 100
        buffer.replace([200, top, 900, 700].pack('l4'))
        1
      end

      def CreateRectRgn(*bounds)
        @calls << [:region, bounds]
        handle = @regions.size + 1
        @regions[handle] = bounds
        handle
      end

      def GetWindowRgnBox(_hwnd, buffer)
        return 0 unless live_region

        buffer.replace(live_region.pack('l4'))
        2
      end

      def SetWindowRgn(_hwnd, region, redraw)
        @calls << [:set_region, region.to_i, redraw]
        return 0 if fail_region

        @live_region = @regions[region.to_i]
        1
      end

      def DeleteObject(region)
        @calls << [:delete, region]
        1
      end

      def DwmSetWindowAttribute(_hwnd, attribute, value, size)
        @calls << [:dwm, attribute, value.unpack1('L'), size]
        0
      end
    end.new(content_hwnd)
  end
  let(:workers) { [] }
  let(:controller) do
    described_class.new(win32: win32, frame: frame, thread_factory: ->(&work) { workers << work },
                        sleeper: ->(*) {}, clock: -> { 0.0 })
  end

  def render(generation, presentation = {})
    tree = Struct.new(:props).new({ presentation: presentation })
    Struct.new(:generation, :tree, :facilities).new(generation, tree, { presentation: {} })
  end

  def discover
    controller.start(42)
    workers.shift.call
  end

  def native_calls(kind) = frame.calls.select { |call| call.first == kind }

  it 'clips the title bar off at the page top, measured per monitor, and drops the Windows 11 outline' do
    controller.update(render(1, borderless: true))
    discover

    expect(frame.calls).to eq([
                                [:dpi, -4],
                                [:region, [0, 31, 0x7FFF, 0x7FFF]], [:set_region, 1, 1],
                                [:dwm, 34, 0xFFFF_FFFE, 4], [:dwm, 33, 1, 4], [:dpi, 0x11]
                              ])
  end

  it 'leaves an ordinary window alone and restores the frame when borderless is turned off' do
    discover
    controller.update(render(2))
    expect(frame.calls).to be_empty

    controller.update(render(3, borderless: true))
    frame.calls.clear
    controller.update(render(4, borderless: false))
    expect(frame.calls).to eq([[:dpi, -4], [:set_region, 0, 1], [:dwm, 34, 0xFFFF_FFFF, 4], [:dwm, 33, 0, 4], [:dpi, 0x11]])
  end

  it 'avoids rewriting a matching region and updates it at a different title bar height' do
    discover
    controller.update(render(2, borderless: true))
    controller.update(render(3, borderless: true))
    expect(native_calls(:set_region).size).to eq(1)

    frame.content_top = 146
    controller.update(render(4, borderless: true))
    expect(native_calls(:region).last).to eq([:region, [0, 46, 0x7FFF, 0x7FFF]])
  end

  it 'reapplies a missing or replaced clip at the same title bar height' do
    controller.update(render(1, borderless: true))
    discover

    frame.live_region = nil
    controller.update(render(2, borderless: true))
    frame.live_region = [0, 0, 800, 600]
    controller.update(render(3, borderless: true))

    expect(native_calls(:set_region)).to eq([[:set_region, 1, 1], [:set_region, 2, 1], [:set_region, 3, 1]])
    expect(frame.live_region).to eq([0, 31, 0x7FFF, 0x7FFF])
  end

  it 'restores the DWM defaults without clearing a region that replaced our clip' do
    controller.update(render(1, borderless: true))
    discover
    frame.live_region = [0, 0, 800, 600]
    frame.calls.clear

    controller.update(render(2))

    expect(native_calls(:set_region)).to be_empty
    expect(native_calls(:dwm)).to eq([[:dwm, 34, 0xFFFF_FFFF, 4], [:dwm, 33, 0, 4]])
  end

  it 'updates a previous clip when the page moves to the very top of the frame' do
    controller.update(render(1, borderless: true))
    discover
    frame.content_top = 100

    controller.update(render(2, borderless: true))

    expect(frame.live_region).to eq([0, 0, 0x7FFF, 0x7FFF])
  end

  it 'leaves the frame alone when it cannot enter the physical DPI context' do
    frame.fail_dpi = true
    controller.update(render(1, borderless: true))
    discover

    expect(frame.calls).to eq([[:dpi, -4]])
  end

  it 'waits for the page child before clipping, and refuses an ambiguous measurement' do
    frame.children = []
    discover
    controller.update(render(2, borderless: true))
    expect(native_calls(:set_region)).to be_empty

    frame.children = [content_hwnd, content_hwnd]
    controller.update(render(3, borderless: true))
    expect(native_calls(:set_region)).to be_empty

    frame.children = [content_hwnd]
    controller.update(render(4, borderless: true))
    expect(native_calls(:set_region).size).to eq(1)
  end

  it 'says once that the page could not be measured, and again only after it could' do
    warned = []
    allow(Lich::WebUI::WindowPresentation).to receive(:warn_unclipped) { |pages| warned << pages }
    frame.children = []
    controller.update(render(1, borderless: true))
    discover
    expect(warned).to be_empty # the page surface may not exist yet

    frame.children = [content_hwnd, content_hwnd]
    controller.update(render(2, borderless: true))
    controller.update(render(3, borderless: true))
    expect(warned).to eq([2])

    frame.children = [content_hwnd]
    controller.update(render(4, borderless: true))
    frame.children = []
    controller.update(render(5, borderless: true))
    controller.update(render(6))
    expect(warned).to eq([2, 0])
  end

  it 'skips a page child that cannot be measured without raising inside the native callback' do
    frame.fail_child_rect = true
    expect(Lich::WebUI::WindowPresentation).not_to receive(:warn_failure)
    discover
    controller.update(render(2, borderless: true))
    expect(native_calls(:set_region)).to be_empty
    expect(native_calls(:dpi)).to eq([[:dpi, -4], [:dpi, 0x11]])
  end

  it 'never clips a window whose owner changed since discovery' do
    discover
    win32.owner_pid = 99
    controller.update(render(2, borderless: true))
    expect(native_calls(:set_region)).to be_empty
  end

  it 'frees a region the system refused and reports the failure' do
    frame.fail_region = true
    discover
    expect(Lich::WebUI::WindowPresentation).to receive(:warn_failure).with(an_instance_of(Lich::WebUI::Error))
    controller.update(render(2, borderless: true))
    expect(native_calls(:delete)).to eq([[:delete, 1]])
    expect(native_calls(:dpi)).to eq([[:dpi, -4], [:dpi, 0x11]])
  end

  it 'does nothing for borderless without region bindings' do
    plain = described_class.new(win32: win32, frame: nil, thread_factory: ->(&work) { work.call },
                                sleeper: ->(*) {}, clock: -> { 0.0 })
    plain.start(42)
    expect { plain.update(render(2, borderless: true)) }.not_to raise_error
    expect(frame.calls).to be_empty
  end
end

RSpec.describe Lich::WebUI::WindowPresentation do
  it 'advertises borderless only when the region and DWM bindings load' do
    allow(described_class).to receive(:available?).and_return(true)
    allow(described_class).to receive(:frame_bindings).and_return(Module.new)
    expect(described_class.support).to include(borderless: true, always_on_top: true, opacity: true, hidden: true)

    allow(described_class).to receive(:frame_bindings).and_return(nil)
    expect(described_class.support).to eq(always_on_top: true, opacity: true, hidden: true)

    allow(described_class).to receive(:available?).and_return(false)
    expect(described_class.support).to eq({})
  end
end
