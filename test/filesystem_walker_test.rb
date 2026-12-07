# frozen_string_literal: true

require "minitest/autorun"
require "fileutils"
require "tmpdir"
require "dcp_inspect"

class FilesystemWalkerTest < Minitest::Test
  EXACT_ASSETMAP_NAMES = ["ASSETMAP", "ASSETMAP.xml"].freeze
  NON_CANDIDATE_NAMES = [
    "assetmap",
    "assetmap.xml",
    "ASSETMAP.XML",
    "ASSETMAP.xml.bak",
    "ASSETMAPXxml",
    "ASSETMAP~"
  ].freeze

  def test_assetmap_candidates_are_precisely_the_two_allowed_filenames
    with_discovery_tree do |root|
      walkers.each do |walker|
        assert_equal [".hidden/ASSETMAP.xml", "nested/ASSETMAP", "nested/ASSETMAP.xml"],
                     walker.assetmap_candidates(root),
                     walker.backend.to_s
      end
    end
  end

  def test_fd_and_ruby_backends_have_file_parity_for_a_symlink_root
    skip "fd/fdfind is not installed" unless DcpInspect::FilesystemWalker.find_fd

    with_discovery_tree do |root|
      fd_files = DcpInspect::FilesystemWalker.new(backend: :fd).files(root)
      ruby_files = DcpInspect::FilesystemWalker.new(backend: :ruby).files(root)

      assert_equal fd_files, ruby_files
      assert_includes fd_files, File.join(root, "line\nbreak.mxf")
      refute_includes fd_files, File.join(root, "symlink-file.mxf")
      refute fd_files.any? { |path| path.include?("symlink-directory") }
    end
  end

  def test_auto_backend_prefers_fd
    skip "fd/fdfind is not installed" unless DcpInspect::FilesystemWalker.find_fd

    assert_equal :fd, DcpInspect::FilesystemWalker.new.backend
  end

  def test_staged_links_are_distinct_discovery_roots_only
    Dir.mktmpdir do |parent|
      stage = File.join(parent, 'stage')
      collection = File.join(parent, 'collection')
      ov = File.join(collection, 'ov')
      local = File.join(stage, 'local')
      [ov, local].each do |package|
        FileUtils.mkdir_p(package)
        File.write(File.join(package, 'ASSETMAP'), '')
      end
      File.symlink(collection, File.join(stage, 'collection'))
      File.symlink(collection, File.join(stage, 'duplicate'))
      File.symlink(ov, File.join(stage, 'overlapping'))
      File.symlink(local, File.join(stage, 'local-alias'))
      File.symlink(stage, File.join(stage, 'self'))
      File.symlink(parent, File.join(stage, 'ancestor'))
      File.symlink('missing', File.join(stage, 'dangling'))
      File.symlink('loop', File.join(stage, 'loop'))
      File.symlink(stage, File.join(ov, 'back'))
      File.symlink(ov, File.join(local, 'inside-package'))
      File.symlink(File.join(ov, 'ASSETMAP'), File.join(stage, 'ASSETMAP.xml'))
      walkers.each do |walker|
        assert_equal ['local/ASSETMAP'], walker.assetmap_candidates(stage)
        assert_equal ['collection/ov/ASSETMAP', 'local/ASSETMAP'], walker.assetmap_candidates(stage, follow_symlinks: true)
        %w[ancestor dangling loop].each { |name| assert walker.warnings.any? { |w| w.include?(name) }, name }
        assert_equal ['ASSETMAP'], walker.assetmap_candidates(local, follow_symlinks: true)
      end
    end
  end

  def test_ruby_backend_rejects_a_missing_root
    walker = DcpInspect::FilesystemWalker.new(backend: :ruby)

    assert_raises(DcpInspect::FilesystemWalker::TraversalError) do
      walker.files(File.join(Dir.tmpdir, "dcp-inspect-missing-#{Process.pid}"))
    end
  end

  def test_ruby_backend_reports_and_skips_an_unreadable_directory
    skip "permission behavior cannot be tested as root" if Process.uid.zero?

    Dir.mktmpdir("dcp-inspect-permissions-") do |root|
      unreadable = File.join(root, "unreadable")
      FileUtils.mkdir_p(unreadable)
      File.write(File.join(unreadable, "hidden.mxf"), "")
      FileUtils.chmod(0o000, unreadable)

      walker = DcpInspect::FilesystemWalker.new(backend: :ruby)
      refute_includes walker.files(root), File.join(unreadable, "hidden.mxf")
      refute_empty walker.warnings
    ensure
      FileUtils.chmod(0o700, unreadable) if unreadable && File.exist?(unreadable)
    end
  end

  def test_inaccessible_staging_link_warns_without_hiding_other_packages
    skip "permission behavior cannot be tested as root" if Process.uid.zero?

    Dir.mktmpdir do |parent|
      stage = File.join(parent, 'stage')
      target = File.join(parent, 'unreadable')
      Dir.mkdir(stage)
      Dir.mkdir(target)
      Dir.mkdir(File.join(stage, 'available'))
      File.write(File.join(stage, 'available', 'ASSETMAP'), '')
      File.symlink(target, File.join(stage, 'restricted'))
      File.chmod(0, target)
      walkers.each do |walker|
        assert_equal ['available/ASSETMAP'], walker.assetmap_candidates(stage, follow_symlinks: true)
        assert walker.warnings.any? { |warning| warning.include?('restricted') }
      end
    ensure
      File.chmod(0o700, target) if target && File.exist?(target)
    end
  end

  private

  def walkers
    result = [DcpInspect::FilesystemWalker.new(backend: :ruby)]
    result << DcpInspect::FilesystemWalker.new(backend: :fd) if DcpInspect::FilesystemWalker.find_fd
    result
  end

  def with_discovery_tree
    Dir.mktmpdir("dcp-inspect-walker-") do |parent|
      physical_root = File.join(parent, "physical")
      logical_root = File.join(parent, "logical root;not-shell")
      FileUtils.mkdir_p(File.join(physical_root, "nested"))
      FileUtils.mkdir_p(File.join(physical_root, ".hidden"))
      FileUtils.mkdir_p(File.join(physical_root, "directory-target"))

      EXACT_ASSETMAP_NAMES.each { |name| File.write(File.join(physical_root, "nested", name), "") }
      NON_CANDIDATE_NAMES.each { |name| File.write(File.join(physical_root, "nested", name), "") }
      File.write(File.join(physical_root, ".hidden", "ASSETMAP.xml"), "")
      File.write(File.join(physical_root, ".ignore"), "ignored.mxf\n")
      File.write(File.join(physical_root, "ignored.mxf"), "")
      File.write(File.join(physical_root, "line\nbreak.mxf"), "")
      File.write(File.join(physical_root, "regular.mxf"), "")
      File.write(File.join(physical_root, "directory-target", "inside.mxf"), "")
      File.symlink(File.join(physical_root, "regular.mxf"), File.join(physical_root, "symlink-file.mxf"))
      File.symlink(File.join(physical_root, "directory-target"), File.join(physical_root, "symlink-directory"))
      File.symlink(physical_root, logical_root)

      yield logical_root
    end
  end
end
