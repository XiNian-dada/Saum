use strict;
use warnings;
use DynaLoader;

my ($library, $pid) = @ARGV;
die "invalid helper arguments\n"
  unless defined $library && defined $pid && $pid =~ /\A[1-9][0-9]{0,9}\z/;

$ENV{SAUM_QQ_PROCESS_ID} = $pid;
my $handle = DynaLoader::dl_load_file($library, 0)
  or die "failed to load the media helper\n";
my $symbol = DynaLoader::dl_find_symbol($handle, 'saum_mediaremote_read_qq')
  or die "media helper entry point unavailable\n";
DynaLoader::dl_install_xsub('main::saum_mediaremote_read_qq', $symbol);
saum_mediaremote_read_qq();
