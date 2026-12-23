# frozen_string_literal: true

module Zaniah
  module GPU
    # The native textures of one device, least recently drawn first.
    class TextureCache
      MAX_BYTES = 256 * 1024 * 1024
      # The Vulkan descriptor pool holds 4096 sets, and a frame can add textures before old ones go.
      MAX_ENTRIES = 1024
      Slot = Struct.new(:native, :frame)
      private_constant :Slot

      def initialize(max_bytes: MAX_BYTES, max_entries: MAX_ENTRIES, &destroy)
        @max_bytes, @max_entries, @destroy = max_bytes, max_entries, destroy
        @slots, @bytes, @frame = {}, 0, 0
      end

      # Returns the native texture for `texture`, which the block creates on first use.
      def fetch(texture)
        slot = @slots[texture]
        return slot.native if slot && slot.frame == @frame
        if slot
          @slots.delete(texture)
        else
          slot = Slot.new(yield)
          @bytes += bytes(texture)
        end
        slot.frame = @frame
        @slots[texture] = slot
        slot.native
      end

      # Destroys the oldest textures over the limits, but none that this frame drew.
      def finish_frame
        while @bytes > @max_bytes || @slots.length > @max_entries
          texture, slot = @slots.first
          break if slot.frame == @frame
          @slots.delete(texture)
          @bytes -= bytes(texture)
          @destroy.call(slot.native)
        end
        @frame += 1
      end

      def clear
        @slots.each_value { |slot| @destroy.call(slot.native) }
        @slots.clear
        @bytes = 0
      end

      private

      def bytes(texture) = texture.width * texture.height * (texture.format == :r8 ? 1 : 4)
    end
  end
end
