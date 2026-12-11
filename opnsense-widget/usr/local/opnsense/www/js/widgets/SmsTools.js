export default class SmsTools extends BaseTableWidget {
    constructor(config) {
        super(config);
        this.tickTimeout = 10;
    }

    getGridOptions() {
        return {
            sizeToContent: 380,
        };
    }

    getMarkup() {
        let $container = $('<div></div>');
        let $signalBar = $(
            '<div class="smstools-signal-bar" style="padding: 6px 10px; border-bottom: 1px solid rgba(255, 255, 255, 0.12); display: flex; justify-content: space-between; align-items: center; font-size: 12px;">' +
            '<span class="text-muted">Modem: checking...</span>' +
            '<span></span>' +
            '</div>'
        );
        let $table = this.createTable('smstools-table', {
            headerPosition: 'none',
        });
        $table.find('table').addClass('table-condensed table-striped');
        $container.append($signalBar);
        $container.append($table);
        return $container;
    }

    escapeHtml(text) {
        if (text === null || text === undefined) {
            return '';
        }
        return String(text)
            .replace(/&/g, '&amp;')
            .replace(/</g, '&lt;')
            .replace(/>/g, '&gt;')
            .replace(/"/g, '&quot;')
            .replace(/'/g, '&#039;');
    }

    renderSignal(signal) {
        let $bar = this.$widget ? this.$widget.find('.smstools-signal-bar') : $('.smstools-signal-bar');
        if (!$bar.length) {
            return;
        }
        if (!signal || !signal.available) {
            $bar.html(
                '<span class="text-muted">Modem Signal: N/A</span>' +
                '<span></span>'
            );
            return;
        }

        let pct = signal.percent || 0;
        let color = '#5cb85c';
        let bars = 4;

        if (pct < 25) {
            color = '#d9534f';
            bars = 1;
        } else if (pct < 50) {
            color = '#f0ad4e';
            bars = 2;
        } else if (pct < 75) {
            color = '#5cb85c';
            bars = 3;
        }

        let heights = [4, 7, 10, 14];
        let barsHtml = '<span style="display: inline-flex; align-items: flex-end; gap: 2px; height: 14px; margin-right: 6px;">';
        for (let i = 0; i < 4; i++) {
            let bg = i < bars ? color : 'rgba(255, 255, 255, 0.18)';
            barsHtml += `<span style="width: 3px; height: ${heights[i]}px; background: ${bg}; display: inline-block; border-radius: 1px;"></span>`;
        }
        barsHtml += '</span>';

        let modemHtml = `<span style="font-weight: bold; margin-right: 6px;">${this.escapeHtml(signal.modem)}</span>`;
        let stateHtml = signal.state ? `<span class="text-muted">(${this.escapeHtml(signal.state)})</span>` : '';
        let qualityText = signal.quality ? ` - ${this.escapeHtml(signal.quality)}` : '';
        let detailHtml = `<span style="font-family: monospace;">${pct}% (${signal.dbm} dBm${qualityText})</span>`;

        $bar.html(
            `<div>${modemHtml}${stateHtml}</div>` +
            `<div style="display: flex; align-items: center;">${barsHtml}${detailHtml}</div>`
        );
    }

    async onWidgetTick() {
        const data = await this.ajaxCall('/api/smstools/service/get');

        if (data && data.signal) {
            this.renderSignal(data.signal);
        }

        if (!data || data.status === 'error') {
            let errMsg = data && data.error ? this.escapeHtml(data.error) : 'API error';
            this.updateTable('smstools-table', [[
                `<span class="text-danger">${errMsg}</span>`,
                '',
                ''
            ]]);
            return;
        }

        if (!data.messages || data.messages.length === 0) {
            this.updateTable('smstools-table', [[
                '<span class="text-muted">No SMS messages found</span>',
                '',
                ''
            ]]);
            return;
        }

        let rows = [
            [
                '<strong>Received</strong>',
                '<strong>From</strong>',
                '<strong>Message</strong>'
            ]
        ];

        data.messages.forEach((msg) => {
            let receivedHtml = `<span style="font-family: monospace; white-space: nowrap;">${this.escapeHtml(msg.received)}</span>`;
            let fromHtml = `<span style="font-family: monospace; white-space: nowrap;">${this.escapeHtml(msg.from)}</span>`;
            let bodyHtml = `<span style="font-family: monospace; white-space: pre-wrap; word-break: break-word;">${this.escapeHtml(msg.body)}</span>`;

            rows.push([receivedHtml, fromHtml, bodyHtml]);
        });

        this.updateTable('smstools-table', rows);

        if (this.$widget) {
            this.$widget.find('.grid-row').css({
                'border-bottom': '1px solid rgba(255, 255, 255, 0.08)',
                'border-top': 'none'
            });
        }
    }

    async onMarkupRendered() {
        await this.onWidgetTick();
    }
}
