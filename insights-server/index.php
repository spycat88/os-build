<?php
// The site root: https://insights.retroforge.org/ is both the device endpoint and the stats page.
//
// retroforge-insights sends `User-Agent: retroforge-insights/<payload schema>`; a request carrying
// it gets report.php, everything else (a browser) gets stats.php. The user agent only picks which
// page answers: report.php still validates every field and stats.php still needs its password, so a
// faked user agent gains nothing either way.
declare(strict_types=1);

$ua = $_SERVER['HTTP_USER_AGENT'] ?? '';
if (preg_match('#^retroforge-insights/\d+#', $ua)) {
    require __DIR__ . '/report.php';
} else {
    require __DIR__ . '/stats.php';
}
