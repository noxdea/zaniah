# frozen_string_literal: true

module Zaniah
  module TextSystem
    # Glyph substitution of Apple fonts, which carry a morx table instead of GSUB.
    class Morx
      DELETED = 0xffff
      NONE = 0xffff
      # How many glyphs a rearrangement moves from each end; 3 moves two and swaps them.
      MOVES = [0x00, 0x10, 0x01, 0x11, 0x20, 0x30, 0x02, 0x03, 0x12, 0x13, 0x21, 0x31, 0x22, 0x32, 0x23, 0x33].freeze
      ENTRY_SIZES = {0 => 4, 1 => 8, 2 => 6, 5 => 8}.freeze
      # The selectors that turn an OpenType feature off.
      OFF = {"liga" => [1, 3], "calt" => [36, 1]}.freeze

      Subtable = Data.define(:type, :coverage, :flags, :at)
      Machine = Data.define(:classes, :class_count, :states, :entries, :triggers)

      def initialize(font)
        @font, @data, @values, @machines, @plans = font, font.table("morx"), {}, {}, {}
        @chains = read_chains
      end

      def apply(glyphs, size:, direction: :ltr, features: {}, vertical: false)
        off = OFF.filter_map { |tag, selector| selector if features[tag] == false }
        subtables, triggers = @plans[[off, vertical]] ||= plan(off, vertical)
        return glyphs if triggers && glyphs.none? { |glyph| triggers.key?(glyph.id) }
        run = glyphs.dup
        subtables.each do |subtable|
          descending = subtable.coverage[30] == 1
          # A subtable reads the line from left to right unless it asks for logical order.
          backward = subtable.coverage[28] == 1 ? descending : descending != (direction == :rtl)
          run.reverse! if backward
          process(subtable, run)
          run.reverse! if backward
        end
        return glyphs if run == glyphs
        run.reject { |glyph| glyph.id == DELETED }.map { |glyph| glyph.with(advance: @font.advance(glyph.id, size: size)) }
      end

      private

      def read_chains
        at = 8
        records(at, @data.u32(4), 16) do
          defaults, length, feature_count, subtable_count = Array.new(4) { |index| @data.u32(at + index * 4) }
          raise Error, "invalid morx chain" if length < 16
          settings = records(at + 16, feature_count, 12) do |index|
            entry = at + 16 + index * 12
            [[@data.u16(entry), @data.u16(entry + 2)], @data.u32(entry + 4), @data.u32(entry + 8)]
          end
          cursor = at + 16 + feature_count * 12
          subtables = records(cursor, subtable_count, 12) do
            size, coverage, flags = Array.new(3) { |index| @data.u32(cursor + index * 4) }
            raise Error, "invalid morx subtable" if size < 12
            Subtable.new(coverage & 0xff, coverage, flags, cursor + 12).tap { cursor += size }
          end
          at += length
          [defaults, settings, subtables]
        end
      end

      # A damaged count would otherwise reserve gigabytes before the first record is read.
      def records(at, count, size, &block)
        @data.check(at, count * size)
        Array.new(count, &block)
      end

      # The subtables in use, and the glyphs that can make one of them change the text if that is known.
      # Most text has none of those and needs no further work.
      def plan(off, vertical)
        subtables = @chains.flat_map do |defaults, settings, chain|
          flags = settings.inject(defaults) { |value, (selector, enable, disable)| off.include?(selector) ? value & disable | enable : value }
          chain.select { |subtable| subtable.flags & flags != 0 && (subtable.coverage[29] == 1 || (subtable.coverage[31] == 1) == vertical) }
        end
        triggers = subtables.map { |subtable| triggers(subtable) }
        [subtables, triggers.all? ? triggers.inject({}, :merge) : nil]
      end

      def triggers(subtable)
        return values(subtable.at) if subtable.type == 4
        size = ENTRY_SIZES[subtable.type] or return {}
        machine(subtable.at, size).triggers
      end

      def process(subtable, run)
        triggers = triggers(subtable)
        return if triggers && run.none? { |glyph| triggers.key?(glyph.id) }
        case subtable.type
        when 0 then rearrange(subtable.at, run)
        when 1 then contextual(subtable.at, run)
        when 2 then ligate(subtable.at, run)
        when 4 then run.each_index { |index| substitute(run, index, subtable.at) }
        when 5 then insert(subtable.at, run)
        end
      end

      def substitute(run, index, lookup)
        id = run[index].id
        value = values(lookup)[id] unless id == DELETED
        run[index] = run[index].with(id: value) if value
      end

      def rearrange(at, run)
        first = last = 0
        drive(at, run, 4) do |index, flags, _entry|
          first = index if flags[15] == 1
          last = [index + 1, run.length].min if flags[13] == 1
          move = MOVES[flags & 15]
          left, right = [move >> 4, 2].min, [move & 15, 2].min
          next if move.zero? || first >= last || last - first < left + right || last - first > 64
          part = run[first...last]
          head, tail = part.first(left), part.last(right)
          head = head.reverse if move >> 4 == 3
          tail = tail.reverse if move & 15 == 3
          run[first...last] = tail + part[left...part.length - right] + head
          merge(run, first, last - 1)
        end
      end

      def contextual(at, run)
        offsets = at + @data.u32(at + 16)
        mark, marked = 0, false
        drive(at, run, 8) do |index, flags, entry|
          next if index == run.length && !marked
          [[mark, @data.u16(entry + 4)], [[index, run.length - 1].min, @data.u16(entry + 6)]].each do |position, table|
            substitute(run, position, offsets + @data.u32(offsets + table * 4)) unless table == NONE
          end
          mark, marked = index, true if flags[15] == 1
        end
      end

      def ligate(at, run)
        actions, components, ligatures = [16, 20, 24].map { |offset| at + @data.u32(at + offset) }
        stack = []
        drive(at, run, 6) do |index, flags, entry|
          stack.push(index) if flags[15] == 1 && stack.last != index
          next unless flags[13] == 1 && stack.any? && index < run.length
          action, sum, position = actions + @data.u16(entry + 4) * 4, 0, stack.length
          loop do
            break stack.clear if position.zero?
            position -= 1
            value = @data.u32(action)
            offset = value & 0x3fffffff
            offset -= 0x40000000 if offset[29] == 1
            sum += @data.u16(components + (run[stack[position]].id + offset) * 2)
            if value >> 30 != 0
              run[stack[position]] = run[stack[position]].with(id: @data.u16(ligatures + sum * 2))
              merge(run, stack[position], stack.last)
              stack.pop(stack.length - position - 1).each { |used| run[used] = run[used].with(id: DELETED) }
            end
            break if value[31] == 1
            action += 4
          end
        end
      end

      def insert(at, run)
        glyphs, mark = at + @data.u32(at + 16), 0
        limit = run.length * 8 + 64
        drive(at, run, 8) do |index, flags, entry|
          place = lambda do |position, table, count, before|
            next 0 if table == NONE || run.empty?
            raise Error, "morx insertion limit exceeded" if run.length + count > limit
            source = run[[position, run.length - 1].min]
            added = Array.new(count) { |item| source.with(id: @data.u16(glyphs + (table + item) * 2)) }
            run.insert(position + (before || position >= run.length ? 0 : 1), *added)
            count
          end
          shifted = index + place.call(mark, @data.u16(entry + 6), flags & 31, flags[10] == 1)
          mark = index if flags[15] == 1
          count = place.call(shifted, @data.u16(entry + 4), flags >> 5 & 31, flags[11] == 1)
          flags[14] == 1 ? shifted : shifted + count
        end
      end

      # Yields the position, the flags, and the offset of each entry that the state machine reaches.
      # An insertion returns where the machine goes on.
      def drive(at, run, entry_size)
        machine = machine(at, entry_size)
        state = index = 0
        steps = run.length * 16 + 64
        loop do
          entry = machine.entries + @data.u16(machine.states + (state * machine.class_count + glyph_class(machine, run[index])) * 2) * entry_size
          flags = @data.u16(entry + 2)
          moved = yield index, flags, entry
          index = moved if entry_size == 8 && moved.is_a?(Integer) && moved > index
          state = @data.u16(entry)
          break if index >= run.length
          index += 1 if flags[14].zero? || (steps -= 1).negative?
        end
      end

      def machine(at, entry_size) = @machines[at] ||= read_machine(at, entry_size)

      def read_machine(at, entry_size)
        classes, count = values(at + @data.u32(at + 4)), @data.u32(at)
        states, entries = at + @data.u32(at + 8), at + @data.u32(at + 12)
        raise Error, "invalid morx class count" unless count.between?(4, 0x10000)
        acting = acting_classes(count, states, entries, entry_size)
        # The end of the text and glyphs without a class occur in any text.
        unless acting[0] || acting[1]
          triggers = classes.select { |_, value| acting[value] }
          triggers[DELETED] = 2 if acting[2]
        end
        Machine.new(classes, count, states, entries, triggers)
      end

      # The classes that lead to a change from at least one state that the machine can reach.
      def acting_classes(count, states, entries, entry_size)
        acting, seen, queue = {}, {0 => true}, [0]
        while (state = queue.pop)
          @data.bytes(states + state * count * 2, count * 2).unpack("n*").each_with_index do |number, value|
            entry = entries + number * entry_size
            following = @data.u16(entry)
            queue << following unless seen[following]
            seen[following] = true
            next if acting[value]
            acting[value] = true if case entry_size
            when 4 then @data.u16(entry + 2) & 15 != 0
            when 6 then @data.u16(entry + 2)[13] == 1
            else @data.u32(entry + 4) != 0xffffffff
            end
          end
        end
        acting
      end

      def glyph_class(machine, glyph)
        return 0 unless glyph
        return 2 if glyph.id == DELETED
        value = machine.classes[glyph.id] || 1
        value < machine.class_count ? value : 1
      end

      # All glyphs of the range stand for the same text from now on.
      def merge(run, first, last)
        part = run[first..last]
        start, finish = part.map(&:start).min, part.map(&:finish).max
        (first..last).each { |index| run[index] = run[index].with(start: start, finish: finish) }
      end

      def values(at)
        @values[at] ||= read_values(at).tap { |values| raise Error, "invalid morx lookup" if values.length > 0x10000 }
      end

      def read_values(at)
        case format = @data.u16(at)
        when 0 then array(at + 2, 0, @font.glyph_count)
        when 2, 4
          size, count = @data.u16(at + 2), @data.u16(at + 4)
          total = 0
          Array.new(count) { |index| at + 12 + index * size }.each_with_object({}) do |unit, result|
            last, first = @data.u16(unit), @data.u16(unit + 2)
            next if last == 0xffff || first > last
            raise Error, "overlapping morx segments" if (total += last - first + 1) > 0x10000
            result.update(format == 2 ? (first..last).to_h { |id| [id, @data.u16(unit + 4)] } : array(at + @data.u16(unit + 4), first, last - first + 1))
          end
        when 6
          size, count = @data.u16(at + 2), @data.u16(at + 4)
          Array.new(count) { |index| [@data.u16(at + 12 + index * size), @data.u16(at + 14 + index * size)] }.to_h
        when 8 then array(at + 6, @data.u16(at + 2), @data.u16(at + 4))
        else raise Error, "unsupported morx lookup format #{format}"
        end
      end

      def array(at, first, count)
        @data.check(at, count * 2)
        Array.new(count) { |index| [first + index, @data.u16(at + index * 2)] }.to_h
      end
    end
  end
end
