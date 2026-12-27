# frozen_string_literal: true

# Regenerate with: ruby tools/generate_unicode_tables.rb
# Source and terms: https://www.unicode.org/Public/18.0.0/ucd/
require "net/http"
require "uri"
require "fileutils"

version = "18.0.0"
base = "https://www.unicode.org/Public/#{version}/ucd"
fetch = ->(path) { Net::HTTP.get(URI("#{base}/#{path}")) }
root = File.expand_path("..", __dir__)

classes = Array.new(0x110000, :L)
source = fetch.call("extracted/DerivedBidiClass.txt")
source.each_line do |line|
  next unless line =~ /\A# \@missing: ([0-9A-F]+)\.\.([0-9A-F]+); ([\w_]+)/
  code = {"Right_To_Left" => :R, "Arabic_Letter" => :AL, "European_Terminator" => :ET}.fetch(Regexp.last_match(3), :L)
  (Regexp.last_match(1).to_i(16)..Regexp.last_match(2).to_i(16)).each { |point| classes[point] = code }
end
source.each_line do |line|
  next unless line =~ /\A([0-9A-F]+)(?:\.\.([0-9A-F]+))?\s*;\s*([A-Z][A-Z0-9]*)\b/
  first = Regexp.last_match(1).to_i(16)
  last = (Regexp.last_match(2) || Regexp.last_match(1)).to_i(16)
  code = Regexp.last_match(3).to_sym
  (first..last).each { |point| classes[point] = code }
end

ranges = []
classes.each_with_index do |code, point|
  next if code == :L
  if ranges.last && ranges.last[1] == point - 1 && ranges.last[2] == code
    ranges.last[1] = point
  else
    ranges << [point, point, code]
  end
end

brackets = {}
fetch.call("BidiBrackets.txt").each_line do |line|
  next unless line =~ /\A([0-9A-F]+)\s*;\s*([0-9A-F]+)\s*;\s*([oc])\b/
  brackets[Regexp.last_match(1).to_i(16)] = [Regexp.last_match(2).to_i(16), Regexp.last_match(3).to_sym]
end
mirrors = {}
fetch.call("BidiMirroring.txt").each_line do |line|
  next unless line =~ /\A([0-9A-F]+)\s*;\s*([0-9A-F]+)\b/
  mirrors[Regexp.last_match(1).to_i(16)] = Regexp.last_match(2).to_i(16)
end

output = File.join(root, "lib/zaniah/unicode/bidi_data.rb")
FileUtils.mkdir_p(File.dirname(output))
File.write(output, <<~RUBY)
  # frozen_string_literal: true
  # Generated from Unicode #{version} UCD; do not edit by hand.
  # https://www.unicode.org/terms_of_use.html
  module Zaniah::Unicode::BidiData
    VERSION = #{version.inspect}
    CLASS_RANGES = #{ranges.inspect}.freeze
    BRACKETS = #{brackets.inspect}.freeze
    MIRRORS = #{mirrors.inspect}.freeze
  end
RUBY

fixture = File.join(root, "test/fixtures/unicode/BidiCharacterTest.txt")
FileUtils.mkdir_p(File.dirname(fixture))
File.write(fixture, fetch.call("BidiCharacterTest.txt"))
# Line breaking classes after rule LB1, with the initial (PI) and final (PF) quotes,
# the dotted circle (DC), and unassigned pictographs (IP, or IA beside letters) that later
# rules single out.
property = lambda do |path, default|
  values = Array.new(0x110000, default)
  assign = ->(match) { (match[1].to_i(16)..(match[2] || match[1]).to_i(16)).each { |point| values[point] = match[3].to_sym } }
  lines = fetch.call(path).lines
  lines.each { |line| line.match(/\A# @missing: ([0-9A-F]+)(?:\.\.([0-9A-F]+))?\s*;\s*(\w+)/)&.then(&assign) }
  lines.each { |line| line.match(/\A([0-9A-F]+)(?:\.\.([0-9A-F]+))?\s*;\s*(\w+)/)&.then(&assign) }
  values
end
breaks = property.call("LineBreak.txt", :XX)
widths = property.call("EastAsianWidth.txt", :N)
categories = property.call("extracted/DerivedGeneralCategory.txt", :Cn)
pictographs = fetch.call("emoji/emoji-data.txt").scan(/^([0-9A-F]+)(?:\.\.([0-9A-F]+))?\s*;\s*Extended_Pictographic\b/)
  .flat_map { |first, last| (first.to_i(16)..(last || first).to_i(16)).to_a }.to_h { |point| [point, true] }
long = {"Unknown" => :XX, "Ideographic" => :ID, "Prefix_Numeric" => :PR, "Neutral" => :N, "Wide" => :W}
break_ranges = []
breaks.each_with_index do |code, point|
  code = long.fetch(code.to_s, code)
  category = categories[point]
  unassigned = pictographs[point] && category == :Cn
  code = case code
  when :AI, :SG, :XX then unassigned ? :IA : :AL
  when :SA then %i[Mn Mc].include?(category) ? :CM : :AL
  when :CJ then :NS
  when :QU then {Pi: :PI, Pf: :PF}.fetch(category, :QU)
  when :ID then unassigned ? :IP : :ID
  else code
  end
  code = :DC if point == 0x25CC
  wide = %i[F W H].include?(long.fetch(widths[point].to_s, widths[point]))
  last = break_ranges.last
  if last && last[2] == code && last[3] == wide
    last[1] = point
  else
    break_ranges << [point, point, code, wide]
  end
end
# Nearly all characters are narrow AL, so only the others are listed.
break_ranges.reject! { |_, _, code, wide| code == :AL && !wide }
rows = break_ranges.map { |first, last, code, wide| "#{first} #{last - first} #{code}#{"+" if wide}" }
File.write(File.join(root, "lib/zaniah/unicode/line_break_data.rb"), <<~RUBY)
  # frozen_string_literal: true
  # Generated from Unicode #{version} UCD; do not edit by hand.
  # https://www.unicode.org/terms_of_use.html
  module Zaniah::Unicode::LineBreakData
    VERSION = #{version.inspect}
    # First character and further characters, class, and "+" for wide characters.
    RANGES = #{rows.join(",").inspect}.split(",").map do |row|
      first, length, code = row.split
      first = first.to_i
      [first, first + length.to_i, code.delete("+").to_sym, code.end_with?("+")].freeze
    end.freeze
  end
RUBY
File.write(File.join(root, "test/fixtures/unicode/LineBreakTest.txt"), fetch.call("auxiliary/LineBreakTest.txt").gsub(/\t#.*/, ""))

combining = property.call("extracted/DerivedCombiningClass.txt", :"0")
combining_ranges = combining.each_with_index.chunk_while { |(a, _), (b, _)| a == b }
  .filter_map { |run| [run.first[1], run.last[1], run.first[0].to_s.to_i] unless %i[0 Not_Reordered].include?(run.first[0]) }
File.write(File.join(root, "lib/zaniah/unicode/combining_class_data.rb"), <<~RUBY)
  # frozen_string_literal: true
  # Generated from Unicode #{version} UCD; do not edit by hand.
  # https://www.unicode.org/terms_of_use.html
  module Zaniah::Unicode::CombiningClassData
    RANGES = #{combining_ranges.inspect}.freeze
  end
RUBY

# OpenType tags differ from ISO 15924 for a few scripts.
tags = {"Hira" => "kana", "Laoo" => "lao ", "Nkoo" => "nko ", "Vaii" => "vai ", "Yiii" => "yi  "}
names = fetch.call("PropertyValueAliases.txt").scan(/^sc ; (\w+)\s*; (\w+)/).to_h { |code, name| [name, tags.fetch(code, code.downcase)] }
script_ranges = fetch.call("Scripts.txt").scan(/^([0-9A-F]+)(?:\.\.([0-9A-F]+))?\s*; (\w+)/)
  .reject { |_, _, name| %w[Common Inherited].include?(name) }
  .map { |first, last, name| [first.to_i(16), (last || first).to_i(16), names.fetch(name)] }.sort
  .chunk_while { |before, after| after[0] == before[1] + 1 && after[2] == before[2] }.map { |run| [run.first[0], run.last[1], run.first[2]] }
File.write(File.join(root, "lib/zaniah/unicode/script_data.rb"), <<~RUBY)
  # frozen_string_literal: true
  # Generated from Unicode #{version} UCD; do not edit by hand.
  # https://www.unicode.org/terms_of_use.html
  module Zaniah::Unicode::ScriptData
    RANGES = #{script_ranges.inspect}.freeze
  end
RUBY

puts "Unicode #{version}: #{ranges.length} ranges, #{brackets.length} brackets, #{mirrors.length} mirrors, #{rows.length} line break ranges"
