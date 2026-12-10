<?php

namespace OPNsense\SmsTools\Api;

use OPNsense\Base\ApiControllerBase;

class ServiceController extends ApiControllerBase
{
    private function getModemSignal()
    {
        $info = array(
            'available' => false,
            'modem'     => '',
            'state'     => '',
            'dbm'       => null,
            'quality'   => '',
            'percent'   => 0
        );

        $file = '/var/log/smsd_stats/status';
        if (!file_exists($file) || !is_readable($file)) {
            return $info;
        }

        $raw = @file_get_contents($file);
        if ($raw === false || trim($raw) === '') {
            return $info;
        }

        if (preg_match('/^([^\ss:]+):\s*[^,]+\,\s*([^,\s]+).*?ssi:\s*(-?\d+)\s*dBm(?:\s*\\(([^)]+)\))?/m', $raw, $m)) {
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

    public function getAction()
    {
        $logFile = '/var/tmp/sms.log';
        $result = array(
            'status'   => 'ok',
            'signal'   => $this->getModemSignal(),
            'messages' => array(),
            'error'    => null
        );

        if (!file_exists($logFile)) {
            $result['status'] = 'empty';
            $result['error'] = 'Log file not found';
            return $result;
        }

        if (!is_readable($logFile)) {
            $result['status'] = 'error';
            $result['error'] = 'Log file is not readable by wwwonly (check chown root:wwwonly and chmod 640)';
            return $result;
        }

        $fp = @fopen($logFile, 'rb');
        if ($fp === false) {
            $result['status'] = 'error';
            $result['error'] = 'Failed to open log file';
            return $result;
        }

        $readBytes = 32768;
        fseek($fp, 0, SEEK_END);
        $fileSize = ftell($fp);
        $offset = max(0, $fileSize - $readBytes);
        fseek($fp, $offset, SEEK_SET);
        $content = fread($fp, $readBytes);
        fclose($fp);

        if ($content === false || trim($content) === '') {
            $result['status'] = 'empty';
            return $result;
        }

        $content = str_replace(array("\r\n", "\r"), "\n", $content);

        if ($offset > 0) {
            $firstHeaderPos = strpos($content, '====== SMS received:');
            if ($firstHeaderPos !== false) {
                $content = substr($content, $firstHeaderPos);
            }
        }

        $blocks = preg_split('/(?=^====== SMS received:)/m', $content, -1, PREG_SPLIT_NO_EMPTY);
        $parsedMessages = array();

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

            $parsedMessages[] = array(
                'received' => $received,
                'from'     => $from,
                'body'     => $bodyPart
            );
        }

        $result['messages'] = array_slice(array_reverse($parsedMessages), 0, 10);

        return $result;
    }
}
