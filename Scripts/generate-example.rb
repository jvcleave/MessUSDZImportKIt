#!/usr/bin/env ruby
# Run only to regenerate the example project. Requires the xcodeproj gem.
require 'xcodeproj'
repo = File.expand_path('..', __dir__)
folder = File.join(repo, 'Examples/USDZImportExample')
project = Xcodeproj::Project.new(File.join(folder, 'USDZImportExample.xcodeproj'))
target = project.new_target(:application, 'USDZImportExample', :osx, '15.6')
group = project.main_group.new_group('USDZImportExample', 'USDZImportExample')
Dir[File.join(folder, 'USDZImportExample/*.swift')].sort.each do |path|
  target.source_build_phase.add_file_reference(group.new_file(File.basename(path)))
end
package = project.new(Xcodeproj::Project::Object::XCLocalSwiftPackageReference)
package.relative_path = '../..'
project.root_object.package_references << package
product = project.new(Xcodeproj::Project::Object::XCSwiftPackageProductDependency)
product.product_name = 'MessUSDZImportKit'
product.package = package
target.package_product_dependencies << product
build_file = project.new(Xcodeproj::Project::Object::PBXBuildFile)
build_file.product_ref = product
target.frameworks_build_phase.files << build_file
target.build_configurations.each do |config|
  config.build_settings.merge!({
    'PRODUCT_BUNDLE_IDENTIFIER' => 'com.jvcleave.USDZImportExample',
    'SWIFT_VERSION' => '6.0',
    'MARKETING_VERSION' => '0.1.0',
    'CURRENT_PROJECT_VERSION' => '1',
    'SWIFT_STRICT_CONCURRENCY' => 'complete',
    'GENERATE_INFOPLIST_FILE' => 'YES',
    'INFOPLIST_FILE' => 'USDZImportExample/Info.plist',
    'MACOSX_DEPLOYMENT_TARGET' => '15.6',
    'ARCHS' => 'arm64',
    'CODE_SIGN_STYLE' => 'Automatic',
    'ENABLE_APP_SANDBOX' => 'YES',
    'CODE_SIGN_ENTITLEMENTS' => 'USDZImportExample/USDZImportExample.entitlements',
    'ENABLE_HARDENED_RUNTIME' => 'YES',
    'LD_RUNPATH_SEARCH_PATHS' => ['$(inherited)', '@executable_path/../Frameworks'],
    'ASSETCATALOG_COMPILER_APPICON_NAME' => '',
  })
  if ENV['USDZ_EXAMPLE_DEVELOPMENT_TEAM']
    config.build_settings['DEVELOPMENT_TEAM'] = ENV['USDZ_EXAMPLE_DEVELOPMENT_TEAM']
  end
end
project.save
scheme = Xcodeproj::XCScheme.new
scheme.add_build_target(target)
scheme.set_launch_target(target)
scheme.save_as(project.path, target.name, true)

# The app's entitlements and document declaration are generated alongside its initial project.
Xcodeproj::Plist.write_to_path({
  'com.apple.security.app-sandbox' => true,
  'com.apple.security.files.user-selected.read-only' => true
}, File.join(folder, 'USDZImportExample/USDZImportExample.entitlements'))
Xcodeproj::Plist.write_to_path({
  'LSApplicationCategoryType' => 'public.app-category.developer-tools',
  'CFBundleDocumentTypes' => [{
    'CFBundleTypeName' => 'USDZ Model',
    'CFBundleTypeRole' => 'Viewer',
    'LSHandlerRank' => 'Alternate',
    'LSItemContentTypes' => ['com.pixar.universal-scene-description-mobile']
  }]
}, File.join(folder, 'USDZImportExample/Info.plist'))
