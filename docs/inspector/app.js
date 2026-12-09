(function () {
  'use strict';

  const fileInput = document.getElementById('ipa-file-input');
  const pickBtn = document.getElementById('pick-btn');
  const dropZone = document.getElementById('drop-zone');
  const scanFrameworksCheckbox = document.getElementById('scan-frameworks');
  const progressWrap = document.getElementById('progress-wrap');
  const progressFill = document.getElementById('progress-fill');
  const progressText = document.getElementById('progress-text');
  const errorBox = document.getElementById('error-box');
  const resultWrap = document.getElementById('result-wrap');
  const verdictBox = document.getElementById('verdict-box');
  const verdictTitle = document.getElementById('verdict-title');
  const verdictDetail = document.getElementById('verdict-detail');
  const metaGrid = document.getElementById('meta-grid');
  const sdkSection = document.getElementById('sdk-section');
  const copyBtn = document.getElementById('copy-summary-btn');

  let lastSummaryText = '';
  let activeScanController = null;

  function formatSize(bytes) {
    if (!Number.isFinite(bytes)) return '-';
    if (bytes >= 1024 * 1024) return (bytes / 1048576).toFixed(2) + ' MB';
    if (bytes >= 1024) return (bytes / 1024).toFixed(1) + ' KB';
    return bytes + ' B';
  }

  function clearEl(el) {
    while (el.firstChild) el.removeChild(el.firstChild);
  }

  function addKV(grid, label, value) {
    const item = document.createElement('div');
    item.className = 'kv-item';
    const k = document.createElement('div');
    k.className = 'k';
    k.textContent = label;
    const v = document.createElement('div');
    v.className = 'v';
    v.textContent = value;
    item.appendChild(k);
    item.appendChild(v);
    grid.appendChild(item);
  }

  function addTagGroup(container, title, items, tagClass, emptyText) {
    const block = document.createElement('div');
    block.style.marginBottom = '14px';
    const h = document.createElement('div');
    h.className = 'section-title';
    h.textContent = title;
    block.appendChild(h);

    const list = document.createElement('div');
    list.className = 'tag-list';
    if (!items || items.length === 0) {
      const span = document.createElement('span');
      span.className = 'tag tag-muted';
      span.textContent = emptyText;
      list.appendChild(span);
    } else {
      for (const txt of items) {
        const span = document.createElement('span');
        span.className = `tag ${tagClass}`;
        span.textContent = txt;
        list.appendChild(span);
      }
    }
    block.appendChild(list);
    container.appendChild(block);
  }

  function buildSummaryText(res) {
    const macho = res.macho || {};
    const cryptStr =
      macho.cryptid === null || macho.cryptid === undefined
        ? '无加密段 (未加密)'
        : `${macho.cryptid} (${macho.cryptCmd || 'LC_ENCRYPTION_INFO'})`;
    return [
      'AutoSkip IPA 本地体检摘要',
      `结论: ${res.verdictTitle}`,
      `应用: ${res.appName || '-'} (${res.bundleId || '-'}) v${res.version || '-'}`,
      `包大小: ${formatSize(res.fileSize)} | 主二进制: ${res.executableName || '-'}`,
      `架构: ${(macho.architectures || []).join(', ') || '-'} | cryptid: ${cryptStr}`,
      `L2 已知开屏 SDK: ${(res.supportedSdks || []).join(', ') || '无'}`,
      `未覆盖广告 SDK: ${(res.uncoveredSdks || []).join(', ') || '无'}`,
      `疑似 *Splash* 类: ${(res.splashCandidates || []).slice(0, 8).join(', ') || '无'}`,
    ].join('\n');
  }

  async function handleFile(file) {
    if (!file) return;
    if (activeScanController) {
      activeScanController.abort();
    }
    const controller = new AbortController();
    activeScanController = controller;

    errorBox.classList.add('hidden');
    resultWrap.classList.add('hidden');
    progressWrap.classList.remove('hidden');
    progressFill.style.width = '3%';
    progressText.textContent = `准备解析 ${file.name} (${formatSize(file.size)})...`;

    const t0 = performance.now();
    try {
      const res = await window.AutoSkipInspector.inspectIPAFile(file, {
        scanFrameworks: scanFrameworksCheckbox.checked,
        signal: controller.signal,
        onProgress: (p) => {
          if (controller.signal.aborted) return;
          progressFill.style.width = `${p.percent}%`;
          progressText.textContent = p.message;
        },
      });
      if (controller.signal.aborted) return;
      const elapsedSec = ((performance.now() - t0) / 1000).toFixed(2);
      progressFill.style.width = '100%';
      progressText.textContent = `体检完成，耗时 ${elapsedSec} 秒（0 KB 上传）`;

      verdictBox.className = `verdict-box verdict-${res.verdict}`;
      verdictTitle.textContent = res.verdictTitle;
      verdictDetail.textContent = res.verdictDetail;

      clearEl(metaGrid);
      addKV(metaGrid, '应用名称', res.appName || '-');
      addKV(metaGrid, 'Bundle ID', res.bundleId || '-');
      addKV(metaGrid, '版本 / 最低系统', `${res.version || '-'} / iOS ${res.minOS || '-'}`);
      addKV(metaGrid, '文件体积 / 主程序', `${formatSize(res.fileSize)} / ${res.executableName || '-'}`);
      if (res.macho) {
        addKV(
          metaGrid,
          'Mach-O 架构切片',
          `${(res.macho.architectures || []).join(', ') || '-'}${res.macho.isFat ? ' (Fat)' : ' (Thin)'}`
        );
        const cryptLabel =
          res.macho.cryptid === null || res.macho.cryptid === undefined
            ? '无加密段（未加密）'
            : `${res.macho.cryptid} (${res.macho.cryptCmd})`;
        addKV(metaGrid, '脱壳状态 (cryptid)', cryptLabel);
      }

      clearEl(sdkSection);
      addTagGroup(
        sdkSection,
        '命中 AutoSkipMVP L2 商业开屏 SDK（预计零闪烁静音）',
        res.supportedSdks,
        'tag-ok',
        '未检测到已知 L2 SDK（将由 L3 视图跳过引擎兜底）'
      );
      addTagGroup(
        sdkSection,
        '检测到未覆盖 L2 的其他广告 SDK（主靠 L3 兜底）',
        res.uncoveredSdks,
        'tag-warn',
        '无'
      );
      addTagGroup(
        sdkSection,
        '疑似 *Splash* 开屏类名候选（前 15 个）',
        res.splashCandidates,
        '',
        '无明显 *Splash* 类名'
      );
      const fwPreview = (res.frameworks || []).slice(0, 24);
      if ((res.frameworks || []).length > 24) {
        fwPreview.push(`...+${res.frameworks.length - 24} 个`);
      }
      addTagGroup(
        sdkSection,
        `内嵌 Frameworks / Dylibs（共 ${(res.frameworks || []).length} 个）`,
        fwPreview,
        'tag-muted',
        '无内嵌框架'
      );

      lastSummaryText = buildSummaryText(res);
      resultWrap.classList.remove('hidden');
    } catch (err) {
      if (controller.signal.aborted || (err && err.name === 'AbortError')) {
        return;
      }
      progressWrap.classList.add('hidden');
      errorBox.textContent = `解析失败：${err && err.message ? err.message : String(err)}`;
      errorBox.classList.remove('hidden');
    } finally {
      if (activeScanController === controller) {
        activeScanController = null;
      }
    }
  }

  pickBtn.addEventListener('click', (e) => {
    e.stopPropagation();
    fileInput.value = '';
    fileInput.click();
  });

  dropZone.addEventListener('click', () => {
    fileInput.value = '';
    fileInput.click();
  });

  fileInput.addEventListener('change', (e) => {
    const file = e.target.files && e.target.files[0];
    if (file) handleFile(file);
  });

  dropZone.addEventListener('dragover', (e) => {
    e.preventDefault();
    dropZone.classList.add('drag-over');
  });

  dropZone.addEventListener('dragleave', () => {
    dropZone.classList.remove('drag-over');
  });

  dropZone.addEventListener('drop', (e) => {
    e.preventDefault();
    dropZone.classList.remove('drag-over');
    const file = e.dataTransfer && e.dataTransfer.files && e.dataTransfer.files[0];
    if (file) handleFile(file);
  });

  copyBtn.addEventListener('click', async () => {
    if (!lastSummaryText) return;
    try {
      await navigator.clipboard.writeText(lastSummaryText);
      copyBtn.textContent = '已复制脱敏摘要';
      setTimeout(() => {
        copyBtn.textContent = '复制脱敏体检摘要';
      }, 1800);
    } catch (_) {
      copyBtn.textContent = '请手动长按复制';
    }
  });
})();
