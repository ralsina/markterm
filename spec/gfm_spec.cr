require "./spec_helper"

private def table_visible_lines(result : String)
  result.gsub(/\e\[[0-9;]*[mGKH]|\e\]8;;[^\e]*\e\\/, "").lines.reject(&.strip.empty?)
end

private def assert_table_aligned(result : String, max_width : Int32? = nil)
  lines = table_visible_lines(result)
  width = Terminal.display_width(lines.first)
  width.should be <= max_width if max_width
  lines.each { |line| Terminal.display_width(line).should eq(width) }
  borders = lines.select(&.includes?('│')).map do |line|
    line.chars.each_index.select { |index| line[index] == '│' }.map do |index|
      Terminal.display_width(line[0, index])
    end.to_a
  end
  junctions = lines.first.chars.each_index.select { |index| "┌┬┐".includes?(lines.first[index]) }.map do |index|
    Terminal.display_width(lines.first[0, index])
  end.to_a
  borders.first.should eq(junctions)
  borders.each(&.should(eq(borders.first)))
end

describe "GFM rendering (to_term)" do
  options = Markd::Options.new
  options.gfm = true

  it "renders headings with their level when no color reaches the terminal" do
    Colorize.enabled = false
    begin
      result = Markd.to_term("# Top\n\n## Sub", options)
      result.should contain("# Top")
      result.should contain("## Sub")
    ensure
      Colorize.enabled = true
    end
  end

  it "drops the ATX hashes when color carries the hierarchy" do
    result = Markd.to_term("# Top\n\n## Sub", options)
    visible = result.gsub(/\e\[[0-9;]*[mGKH]/, "")
    visible.should contain("Top")
    visible.should_not contain("# Top")
  end

  it "renders task list checkboxes" do
    result = Markd.to_term("- [x] done thing\n- [ ] open thing", options)
    result.should contain("[x]")
    result.should contain("[ ]")
    result.should contain("done thing")
    result.should contain("open thing")
    # They must not be renumbered as an ordered list
    result.should_not match(/\d\. /)
  end

  it "renders bullet lists with bullet markers" do
    result = Markd.to_term("- one\n- two", options)
    result.should contain("•")
    result.should_not match(/\d\. /)
  end

  it "renders ordered lists with numbers" do
    result = Markd.to_term("1. one\n2. two", options)
    result.should contain("1.")
    result.should contain("2.")
  end

  it "renders the alert title in a quote gutter" do
    result = Markd.to_term("> [!NOTE]\n> note body", options)
    result.should contain("NOTE")
    result.should contain("│")
    result.should contain("note body")
  end

  it "colors the alert gutter per type, like the PDF borders" do
    accents = {
      "NOTE" => "\e[34m", "TIP" => "\e[32m", "IMPORTANT" => "\e[35m",
      "WARNING" => "\e[33m", "CAUTION" => "\e[31m",
    }
    accents.each do |keyword, color|
      result = Markd.to_term("> [!#{keyword}]\n> body", options)
      result.should contain("#{color}│"), "#{keyword} gutter should be #{color}"
    end
  end

  it "renders tables with all rows" do
    markdown = "| Name | Age |\n|------|-----|\n| Alice | 30 |\n| Bob | 25 |"
    result = Markd.to_term(markdown, options)
    result.should contain("Name")
    result.should contain("Alice")
    result.should contain("Bob")
    # line-drawing table borders (Tablo Modern preset)
    result.should contain("│")
    result.should contain("┌")
  end

  it "wraps wide tables to max_width" do
    markdown = "| Column One | Column Two | Column Three |\n|---|---|---|\n| some long content here | middle sized | tiny |"
    result = Markd.to_term(markdown, options, max_width: 40)
    result.split("\n").each do |line|
      visible = line.gsub(/\e\[[0-9;]*[mGKH]/, "").gsub(/\e\]8;;[^\e]*\e\\/, "")
      visible.size.should be <= 40
    end
    result.should contain("middle")
    result.should contain("sized")
  end

  it "aligns Chinese and mixed Latin cells with and without color" do
    was_enabled = Colorize.enabled?
    markdown = "| 库 | 当前 Linux | 当前 macOS |\n|:---|:---:|---:|\n| GC | 8.2.12，带现有 musl 补丁 | 8.2.12 |\n| libgit2 | 1.9.8-r0 | 未配置 |"
    [false, true].each do |color|
      Colorize.enabled = color
      result = Markd.to_term(markdown, options)
      assert_table_aligned(result)
      table_visible_lines(result).join.should contain("8.2.12，带现有 musl 补丁")
    end
  ensure
    Colorize.enabled = was_enabled unless was_enabled.nil?
  end

  it "wraps styled Chinese by grapheme without losing text or alignment" do
    was_enabled = Colorize.enabled?
    Colorize.enabled = true
    markdown = "| 名称 | 内容 |\n|:---:|---:|\n| 测试 | **中文表格需要正确换行** `代码示例` e\u{0301} |"
    result = Markd.to_term(markdown, options, max_width: 23)
    assert_table_aligned(result, 23)
    cells = table_visible_lines(result).select(&.includes?('│')).skip(1)
    content = cells.map(&.split('│')[2].strip).join.gsub(/\s+/, "")
    content.should eq("中文表格需要正确换行代码示例e\u{0301}")
    result.should contain("\e[1m")
  ensure
    Colorize.enabled = was_enabled unless was_enabled.nil?
  end

  it "preserves wrapped hyperlinks and closes them before table borders" do
    result = Markd.to_term("| Link |\n|---|\n| [中文链接测试文字](https://example.com/中文) |",
      options, force_links: true, max_width: 14)
    assert_table_aligned(result, 14)
    lines = result.lines.select(&.includes?("https://example.com"))
    lines.size.should be > 1
    lines.each do |line|
      line.should contain("\e]8;;https://example.com/%E4%B8%AD%E6%96%87\e\\")
      line.should match(/\e\]8;;\e\\\e\[0m *│/)
    end
    table_visible_lines(result).join.should_not contain("https://example.com")
  end

  it "restores bold on continuation lines and resets it before plain text" do
    was_enabled = Colorize.enabled?
    Colorize.enabled = true
    result = Markd.to_term("| 内容 |\n|---|\n| **中文中文中文中文** 中文中文 |", options, max_width: 14)
    assert_table_aligned(result, 14)
    rows = result.lines.select(&.includes?('│')).skip(1)
    rows.size.should eq(3)
    rows[0].should contain("\e[1m中文中文\e[0m")
    rows[1].should contain("\e[1m中文中文\e[0m")
    rows[2].should contain("\e[22m中文中文\e[0m")
  ensure
    Colorize.enabled = was_enabled unless was_enabled.nil?
  end

  it "preserves duplicate headers and literal private-use characters" do
    markdown = "| 名称 | 名称 |\n|---|---|\n| \u{E000} | 中文 |"
    result = Markd.to_term(markdown, options)
    assert_table_aligned(result)
    result.should contain('\u{E000}')
    table_visible_lines(result).find!(&.includes?('│')).scan(/名称/).size.should eq(2)
  end

  it "preserves styled words when wrapping narrow tables" do
    was_enabled = Colorize.enabled?
    Colorize.enabled = true
    markdown = "| Col A | Col B |\n|---|---|\n| long text content that needs space | `code` and **bold** |"
    result = Markd.to_term(markdown, options, max_width: 30)
    assert_table_aligned(result, 30)
    result.should contain("code")
    result.should contain("and")
    result.should contain("bold")
  ensure
    Colorize.enabled = was_enabled unless was_enabled.nil?
  end

  it "highlights fenced code blocks" do
    code = "```crystal\nputs \"hello\"\n```"
    result = Markd.to_term(code, options)
    result.should contain("puts")
    # Tartrazine's ANSI formatter emits escape sequences
    result.should match(/\e\[/)
  end

  it "falls back to plaintext for unknown code languages" do
    code = "```not-a-real-language\nplain text here\n```"
    result = Markd.to_term(code, options)
    result.should contain("plain text here")
  end

  it "renders html blocks" do
    result = Markd.to_term("<div>\n  some html\n</div>", options)
    result.should contain("some html")
  end

  it "renders nested lists" do
    markdown = "- outer\n  - inner\n- outer again"
    result = Markd.to_term(markdown, options)
    result.should contain("outer")
    result.should contain("inner")
  end
end
