require "fileutils"
require "minitest/autorun"
require "open3"
require "tmpdir"

class CleanOldImagesTest < Minitest::Test
  SCRIPT = File.expand_path("../../bin/clean_old_images", __dir__)
  IMAGES = "events_listing/assets/images"
  VALID_CSV = "name,start_date,image\nConcert,1/12/2026,kept\n"

  def test_prunes_only_images_unreferenced_by_the_downloaded_csv
    with_images do |directory|
      File.write(File.join(directory, "events.csv"), VALID_CSV.sub(",kept", ",unused"))
      File.write(File.join(directory, "download.csv"), VALID_CSV)

      output, status = Open3.capture2e(RbConfig.ruby, SCRIPT, "download.csv", chdir: directory)

      assert status.success?, output
      assert_equal ["kept.webp"], Dir.children(File.join(directory, IMAGES))
    end
  end

  def test_refuses_to_prune_images_from_an_invalid_export
    invalid_exports = [
      "",
      "<h1>Service Unavailable</h1>\n",
      "name,start_date,image\n",
      "name,start_date,image\n,,\n",
      "name,start_date,image\nConcert,1/12/2026\n",
      "name,start_date,image,image\nConcert,1/12/2026,kept,unused\n",
      "name,start_date,image\n\"unterminated\n"
    ]

    invalid_exports.each do |export|
      with_images do |directory|
        File.write(File.join(directory, "events.csv"), VALID_CSV)
        File.write(File.join(directory, "download.csv"), export)

        output, status = Open3.capture2e(RbConfig.ruby, SCRIPT, "download.csv", chdir: directory)

        refute status.success?, "Accepted #{export.inspect}: #{output}"
        assert_equal %w[kept.webp unused.webp], Dir.children(File.join(directory, IMAGES)).sort
        assert_equal VALID_CSV, File.read(File.join(directory, "events.csv"))
      end
    end
  end

  def test_reports_a_poster_removal_failure
    with_images do |directory|
      File.write(File.join(directory, "events.csv"), VALID_CSV)
      FileUtils.mkdir_p(File.join(directory, IMAGES, "unexpected.webp"))

      output, status = Open3.capture2e(RbConfig.ruby, SCRIPT, chdir: directory)

      refute status.success?, output
    end
  end

  private

  def with_images
    Dir.mktmpdir do |directory|
      FileUtils.mkdir_p(File.join(directory, IMAGES))
      %w[kept unused].each { |name| File.write(File.join(directory, IMAGES, "#{name}.webp"), "image") }
      yield directory
    end
  end
end
