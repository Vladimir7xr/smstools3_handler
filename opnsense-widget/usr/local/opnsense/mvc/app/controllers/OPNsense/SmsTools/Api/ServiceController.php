<?php

namespace OPNsense\SmsTools\Api;

use OPNsense\Base\ApiControllerBase;
use OPNsense\Core\Backend;

class ServiceController extends ApiControllerBase
{
    // All file reads go through configd. smsd logs are uucp:dialer-owned
    // and wwwonly has no direct access. configd runs actions as root and
    // returns the raw content of the file.

    // Force $s into valid UTF-8 by replacing invalid byte sequences with
    // the mbstring substitute character. The configd wrapper uses `tail -c`
    // which can split a multi-byte UTF-8 character at the byte boundary.
    // json_encode() returns false on the first invalid byte, which makes
    // the widget silently stop receiving data until the next SMS shifts
    // the cut boundary off the broken character.
    private function sanitizeUtf8($s)
    {
        if (!is_string($s) || $s === '') {
            return '';
        }
        if (function_exists('mb_convert_encoding')) {
            $clean = @mb_convert_encoding($s, 'UTF-8', 'UTF-8');
            if (is_string($clean)) {
                return $clean;
            }
        }
        if (function_exists('iconv')) {
            $clean = @iconv('UTF-8', 'UTF-8//IGNORE', $s);
            if (is_string($clean)) {
                return $clean;
            }
        }
        return $s;
    }

    private function readViaConfigd($action)
    {
        try {
            $backend = new Backend();
            $out = $backend->configdRun('smstools ' . $action);
            return $this->sanitizeUtf8(is_string($out) ? $out : '');
        } catch (\Throwable $e) {
            return '';
        }
    }

    private function parseSignal($raw)
    {
        $info = array(
            'available' => false,
            'modem'     => '',
            'state'     => '',
            'dbm'       => null,
            'quality'   => '',
            'percent'   => 0
        );

        if (!is_string($raw) || trim($raw) === '') {
            return $info;
        }

        if (preg_match('/^([^:\s]+):\s*[^,]+,\s*([^,\s]+).*?ssi:\s*(-?\d+)\s*dBm(?:\s*\(([^)]+)\))?/m', $raw, $m)) {
            $dbm = (int)$m[3];
            $pct = (int)round((($dbm + 113) / 62) * 100);
            $pct = max(0, min(100, $pct));

            $info['available'] = true;
            $info['modem']     = trim($m[1]);
            $info['state']     = trim($m[2]);
            $info['dbm']       = $dbm;
            $info['quality']   = isset($m[4]) ? trim($m[4]) : '';
            $info['percent']   = $pct;
        }

        return $info;
    }

    private function parseMessages($content)
    {
        $messages = array();
        if (!is_string($content) || trim($content) === '') {
            return $messages;
        }

        $content = str_replace(array("\r\n", "\r"), "\n", $content);

        // Partial first block is naturally skipped: it does not start with
        // the "====== SMS received:" marker after the split.
        $blocks = preg_split('/(?=^====== SMS received:)/m', $content, -1, PREG_SPLIT_NO_EMPTY);

        foreach ($blocks as $block) {
            $block = trim($block);
            if (strpos($block, '====== SMS received:') !== 0) {
                continue;
            }

            $parts = explode("\nMessage body:\n", $block, 2);
            $headerPart = $parts[0];
            $bodyPart = isset($parts[1]) ? trim($parts[1]) : '';

            $from = 'Unknown';
            $received = '';

            if (preg_match('/^From:\s*(.+)$/m', $headerPart, $m)) {
                $from = trim($m[1]);
            }

            if (preg_match('/^Received:\s*(.+)$/m', $headerPart, $m)) {
                $received = trim($m[1]);
            } elseif (preg_match('/^====== SMS received:\s*(.+?)\s*======$/m', $headerPart, $m)) {
                $received = trim($m[1]);
            }

            $messages[] = array(
                'received' => $received,
                'from'     => $from,
                'body'     => $bodyPart
            );
        }

        return array_slice(array_reverse($messages), 0, 10);
    }

    public function getAction()
    {
        $result = array(
            'status'   => 'ok',
            'signal'   => array(
                'available' => false,
                'modem'     => '',
                'state'     => '',
                'dbm'       => null,
                'quality'   => '',
                'percent'   => 0
            ),
            'messages' => array(),
            'error'    => null
        );

        $statusRaw = $this->readViaConfigd('raw_status');
        $result['signal'] = $this->parseSignal($statusRaw);

        $smsRaw = $this->readViaConfigd('raw_sms_log');
        if (trim($smsRaw) === '') {
            $result['status'] = 'empty';
            return $result;
        }

        $result['messages'] = $this->parseMessages($smsRaw);

        // Belt-and-suspenders: if sanitization did not catch an invalid byte
        // (e.g. mbstring and iconv are both unavailable), drop the message
        // payload so json_encode() still succeeds and the widget keeps
        // receiving the signal status.
        if (json_encode($result) === false) {
            $result['messages'] = array();
            $result['error'] = 'Messages contained invalid encoding and were omitted';
        }

        return $result;
    }
}
