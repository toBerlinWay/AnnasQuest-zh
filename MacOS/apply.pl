use strict;
use warnings;
use FindBin qw($Bin);
use Digest::SHA;
use File::Copy qw(copy);
use File::Temp qw(tempdir);
use Fcntl qw(:flock);
use JSON::PP qw(decode_json);

my ($variant, $game) = @ARGV;
die "Usage: apply.pl cn|tw|original [game directory]\n"
    unless @ARGV <= 2 && defined $variant && $variant =~ /\A(?:cn|tw|original)\z/;
$game //= "$ENV{HOME}/Library/Application Support/Steam/steamapps/common/Anna's Quest";
my $resources = "$game/Anna's Quest.app/Contents/Resources";
die "未找到游戏资源：$resources\n" unless -f "$resources/data.vis";
my $patch = "$Bin/../patch";
$patch = "$Bin/../source/patch" unless -d $patch;

sub reader {
    open my $fh, '<:raw', $_[0] or die "无法读取 $_[0]：$!\n";
    return $fh;
}

sub hash_file { return Digest::SHA->new(256)->addfile(reader($_[0]))->hexdigest }

sub exact {
    my ($fh, $len) = @_;
    my $n = read($fh, my $bytes, $len);
    die "文件读取失败或已截断\n" unless defined $n && $n == $len;
    return $bytes;
}

sub apply_delta {
    my ($src, $delta, $out, $orig, $want) = @_;
    my $p = reader($delta);
    die "补丁与清单不符：$delta\n" unless exact($p, 69) eq 'AQZP1' . pack('H*', $orig . $want);
    my ($size, $count) = unpack('Q<V', exact($p, 12));
    my $base = reader($src);
    open my $dst, '>:raw', $out or die "$out: $!\n";
    for (1 .. $count) {
        my $type = ord exact($p, 1);
        my $input = $p;
        if ($type == 0) {
            seek($base, unpack('Q<', exact($p, 8)), 0) or die "$src: $!\n";
            $input = $base;
        } elsif ($type != 1) { die "未知的补丁指令：$delta\n" }
        my $len = unpack('V', exact($p, 4));
        die "补丁输出长度错误：$delta\n" if $len > $size;
        $size -= $len;
        while ($len) {
            my $chunk = $len < 1048576 ? $len : 1048576;
            print {$dst} exact($input, $chunk) or die "$out: $!\n";
            $len -= $chunk;
        }
    }
    close $dst or die "$out: $!\n";
    die "补丁长度错误：$delta\n" unless !$size && eof($p);
}

my $manifest = do { local $/; my $fh = reader("$patch/manifest.json"); decode_json(<$fh>) };
my $backup = "$game/_zh_backup";
mkdir $backup or die "$backup: $!\n" unless -d $backup;
open my $lock, '>>', "$backup/.lock" or die "$backup/.lock: $!\n";
flock($lock, LOCK_EX | LOCK_NB) or die "另一个安装程序正在运行：$!\n";
my $stage = tempdir('.aqzh-XXXXXXXX', DIR => $game, CLEANUP => 1);
my @pending;
for my $f (@{$manifest->{files}}) {
    (my $rel = $f->{rel}) =~ tr|\\|/|;
    die "未知的资源路径：$rel\n" unless $rel =~ m{\A(?:data\.vis|videos/video\.vv[0-9]{3})\z};
    (my $name = $rel) =~ tr|/|_|;
    my ($target, $bak, $tmp) = ("$resources/$rel", "$backup/$name", "$stage/$name");
    my $cur = hash_file($target);
    my $orig = $f->{orig};
    my $want = $variant eq 'original' ? $orig : $f->{$variant};
    next if $cur eq $orig && $want eq $orig;
    die "非已知版本，未替换游戏文件：$rel\n" unless grep { $cur eq $f->{$_} } qw(orig cn tw);
    if (!-e $bak && $cur eq $orig) {
        copy($target, "$tmp.bak") or die "备份失败：$rel: $!\n";
        die "备份校验失败：$rel\n" unless hash_file("$tmp.bak") eq $orig;
        rename "$tmp.bak", $bak or die "$bak: $!\n";
    } else {
        die "原版备份缺失或损坏：$bak\n" unless -f $bak && hash_file($bak) eq $orig;
    }
    next if $cur eq $want;
    if ($variant eq 'original') { copy($bak, $tmp) or die "$tmp: $!\n" }
    else { apply_delta($bak, "$patch/$variant/$name.patch", $tmp, $orig, $want) }
    die "输出校验失败：$rel\n" unless hash_file($tmp) eq $want;
    chmod((stat($target))[2] & 0777, $tmp) or die "$tmp: $!\n";
    push @pending, [$tmp, $target];
}
for (@pending) { rename $_->[0], $_->[1] or die "替换失败：$_->[1]: $!；请关闭游戏后重新运行。\n" }
print "完成（$variant），更新了 ", scalar(@pending), " 个文件。\n";
