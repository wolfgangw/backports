# frozen_string_literal: true

require "minitest/autorun"
require "tempfile"
require "open3"
require "dcp_inspect"
require_relative "support/cli_environment"

class DocumentReaderTest < Minitest::Test
  include CLIEnvironment

  def test_missing_and_empty_identifiers_return_nil
    ["", "<Id/>", "<Id> </Id>", "<Id>urn:uuid:</Id>",
     "<AssetList><Asset><Id>urn:uuid:child-id</Id></Asset></AssetList>"].each do |body|
      assert_nil read_uuid("<AssetMap>#{body}</AssetMap>"), body
    end
  end

  def test_reads_infrastructure_and_legacy_subtitle_identifiers
    assert_equal "asset-id", read_uuid('<AssetMap xmlns="urn:test"><Id>urn:uuid:asset-id</Id></AssetMap>')
    assert_equal "subtitle-id", read_uuid('<DCSubtitle><SubtitleID> subtitle-id </SubtitleID></DCSubtitle>')
    assert_equal "metadata-id", read_uuid('<DCMetadata><MetadataID>metadata-id</MetadataID></DCMetadata>')
  end

  def test_missing_assetmap_id_reports_validation_errors_and_continues
    with_cli_environment do |directory, environment|
      %w[a-missing-id b-empty-id c-another-map].each { |name| Dir.mkdir(File.join(directory, name)) }
      namespace = 'http://www.smpte-ra.org/schemas/429-9/2007/AM'
      File.write(File.join(directory, "a-missing-id/ASSETMAP.xml"), "<AssetMap xmlns=\"#{namespace}\"><AssetList/></AssetMap>")
      File.write(File.join(directory, "b-empty-id/ASSETMAP.xml"), "<AssetMap xmlns=\"#{namespace}\"><Id/><AssetList/></AssetMap>")
      id = "01234567-89ab-4cde-8fab-0123456789ab"
      File.write(File.join(directory, "c-another-map/ASSETMAP.xml"), "<AssetMap xmlns=\"#{namespace}\"><Id>urn:uuid:#{id}</Id><AssetList/></AssetMap>")
      result_file = File.join(directory, "result.json")

      _stdout, stderr, status = Open3.capture3(environment, RbConfig.ruby, DcpInspect.executable,
        "--nh", "--na", "--dump-result", result_file, directory)
      assert_equal 1, status.exitstatus, stderr
      result = JSON.parse(File.read(result_file))
      assert result.fetch("errors").any? { |error| error.include?("Schema check") }
      assert_equal 2, result.fetch("errors").count { |error| error.include?("has no Id") }
      assert_includes result.fetch("inspection_run").fetch("assetmaps").map { |am| am.fetch("id") }, id
    end
  end

  def test_reads_utf16_dcsubtitle_with_and_without_byte_order_mark
    [Encoding::UTF_16LE, Encoding::UTF_16BE].product(["\uFEFF", ""]).each do |encoding, mark|
      xml = %(#{mark}<?xml version="1.0" encoding="UTF-16"?>\n<DCSubtitle><SubtitleID>subtitle-id</SubtitleID><Text>Hällo</Text></DCSubtitle>)
      Tempfile.create("dcp-utf16") do |file|
        file.binmode
        file.write(xml.encode(encoding))
        file.flush
        document, errors, failed = reader.read_type("DCSubtitle", file.path, [], false)
        assert document, "#{encoding} #{mark.inspect}: #{errors.inspect}"
        refute failed
        assert_equal "Hällo", document.at_xpath("//Text").text
      end
    end
  end

  def test_error_text_cannot_pose_as_not_xml
    with_reader('<PackingList xmlns:x="Document is empty"/>') do |reader, path|
      document, errors, failed = reader.read_type("PackingList", path, [], false)
      refute document
      assert failed
      assert_match(/Syntax error/, errors.first)
    end
  end

  def test_binary_assets_are_quietly_not_xml
    # TrueType starts with NUL: libxml2 builds no document and Nokogiri raises.
    ["\x00\x01\x00\x00".b, "OTTO".b].each do |magic|
      messages = with_reader(magic) do |reader, path|
        refute reader.xml(path), magic.inspect
        assert_nil reader.asset_uuid(path), magic.inspect
        assert_equal [false, [], false], reader.read_type("PackingList", path, [], false), magic.inspect
      end
      assert_empty messages, magic.inspect
    end
  end

  def test_keeps_the_bytes_of_a_document_but_not_of_essence
    xml = %(<?xml version="1.0" encoding="UTF-8"?>\n<AssetMap><Id>urn:uuid:asset-id</Id></AssetMap>\n)
    Tempfile.create("dcp-bytes") do |file|
      file.write(xml)
      file.flush
      assert_equal xml.b, reader.xml(file.path).source_bytes
      refute_respond_to Nokogiri::XML(xml), :source_bytes
    end
    Tempfile.create("dcp-essence") do |file|
      file.binmode
      file.write("\x06\x0E\x2B\x34".b + "\x00".b * (8 << 20))
      file.flush
      File.open(file.path, "rb") do |io|
        recorder = DcpInspect::XML::DocumentReader::Recorder.new(io)
        begin
          Nokogiri::XML(recorder)
        rescue Nokogiri::XML::SyntaxError => error
          assert_equal DcpInspect::XML::DocumentReader::DOCUMENT_EMPTY, error.code
        end
        assert_operator recorder.bytes.bytesize, :<, 1 << 20
      end
    end
  end

  private

  def reader
    logger = Object.new
    logger.define_singleton_method(:info) { |_message| }
    DcpInspect::XML::DocumentReader.new(logger: logger, mxf_inspector: ->(_) { flunk "XML treated as MXF" })
  end

  def read_uuid(xml)
    Tempfile.create("dcp-id") do |file|
      file.write(xml)
      file.flush
      reader.asset_uuid(file.path)
    end
  end

  def with_reader(content)
    messages = []
    logger = Object.new
    logger.define_singleton_method(:info) { |message| messages << message }
    reader = DcpInspect::XML::DocumentReader.new(logger: logger, mxf_inspector: ->(_) {})
    Tempfile.create("dcp-reader") do |file|
      file.binmode
      file.write(content)
      file.flush
      yield reader, file.path
    end
    messages
  end
end
