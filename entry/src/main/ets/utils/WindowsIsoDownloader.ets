import http from '@ohos.net.http'
import request from '@ohos.request'
import fs from '@ohos.file.fs'
import common from '@ohos.app.ability.common'
import hilog from '@ohos.hilog'

const TAG = 'WindowsIsoDownloader'
const DOMAIN = 0xA00000
const ISO_DIR = '/data/storage/el2/base/haps/entry/files/isos'
const ISO_PATH = `${ISO_DIR}/Win11_ARM64_ChineseSimplified.iso`
const PROFILE_ID = '606624d44113'
const INSTANCE_ID = '560dc9f3-1aa5-4a2f-b63c-9e18f8d0e175'
const ORG_ID = 'y6jn8c31'
const EDITION_ID = '3816' // Windows 11 multi-edition ARM64 ISO
const LOCALE = 'zh-CN'

interface MicrosoftSku {
  Id: number
  Language: string
}

interface MicrosoftSkuResponse {
  Skus?: MicrosoftSku[]
  Errors?: MicrosoftError[]
}

interface MicrosoftDownloadOption {
  Uri: string
  LocalizedProductDisplayName?: string
}

interface MicrosoftDownloadResponse {
  ProductDownloadOptions?: MicrosoftDownloadOption[]
  Errors?: MicrosoftError[]
}

interface MicrosoftError {
  Value: string
}

export interface WindowsIsoProgress {
  stage: string
  receivedBytes: number
  totalBytes: number
}

/** Resolve and download Microsoft's official Windows 11 ARM64 ISO. */
export class WindowsIsoDownloader {
  private static async getText(url: string, referer?: string): Promise<string> {
    const client = http.createHttp()
    try {
      const headers: Record<string, string> = {
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/131 Safari/537.36'
      }
      if (referer) {
        headers['Referer'] = referer
      }
      const response = await client.request(url, {
        method: http.RequestMethod.GET,
        header: headers,
        connectTimeout: 30000,
        readTimeout: 60000,
        expectDataType: http.HttpDataType.STRING
      })
      if (response.responseCode !== 200) {
        throw new Error(`微软服务返回 HTTP ${response.responseCode}`)
      }
      return response.result.toString()
    } finally {
      client.destroy()
    }
  }

  private static newSessionId(): string {
    const hex = '0123456789abcdef'
    let uuid = ''
    for (let i = 0; i < 36; i++) {
      if (i === 8 || i === 13 || i === 18 || i === 23) {
        uuid += '-'
      } else if (i === 14) {
        uuid += '4'
      } else {
        uuid += hex[Math.floor(Math.random() * 16)]
      }
    }
    return uuid
  }

  private static async resolveOfficialUrl(onProgress: (progress: WindowsIsoProgress) => void): Promise<string> {
    const sessionId = WindowsIsoDownloader.newSessionId()
    onProgress({ stage: '正在向微软验证下载会话…', receivedBytes: 0, totalBytes: 0 })

    await WindowsIsoDownloader.getText(
      `https://vlscppe.microsoft.com/tags?org_id=${ORG_ID}&session_id=${sessionId}`)

    const mdt = await WindowsIsoDownloader.getText(
      `https://ov-df.microsoft.com/mdt.js?instanceId=${INSTANCE_ID}&PageId=si&session_id=${sessionId}`)
    const w = /[?&]w=([A-F0-9]+)/.exec(mdt)?.[1] ?? ''
    const rticks = /rticks[^0-9]+(\d{6,})/.exec(mdt)?.[1] ?? ''
    if (!w || !rticks) {
      throw new Error('微软下载验证数据格式已变化，请稍后重试')
    }

    await WindowsIsoDownloader.getText(
      `https://ov-df.microsoft.com/?session_id=${sessionId}&CustomerId=${INSTANCE_ID}` +
      `&PageId=si&w=${w}&mdt=${Date.now()}&rticks=${rticks}`)

    onProgress({ stage: '正在选择 Windows 11 简体中文版…', receivedBytes: 0, totalBytes: 0 })
    const skuText = await WindowsIsoDownloader.getText(
      'https://www.microsoft.com/software-download-connector/api/getskuinformationbyproductedition' +
      `?profile=${PROFILE_ID}&productEditionId=${EDITION_ID}&SKU=undefined` +
      `&friendlyFileName=undefined&Locale=${LOCALE}&sessionID=${sessionId}`)
    const skuResponse = JSON.parse(skuText) as MicrosoftSkuResponse
    if (skuResponse.Errors && skuResponse.Errors.length > 0) {
      throw new Error(skuResponse.Errors[0].Value)
    }
    const sku = skuResponse.Skus?.find((item: MicrosoftSku) => item.Language === 'Chinese (Simplified)')
    if (!sku) {
      throw new Error('微软暂时未返回简体中文 ARM64 镜像')
    }

    onProgress({ stage: '正在获取微软官方限时下载地址…', receivedBytes: 0, totalBytes: 0 })
    const downloadText = await WindowsIsoDownloader.getText(
      'https://www.microsoft.com/software-download-connector/api/GetProductDownloadLinksBySku' +
      `?profile=${PROFILE_ID}&productEditionId=undefined&SKU=${sku.Id}` +
      `&friendlyFileName=undefined&Locale=${LOCALE}&sessionID=${sessionId}`,
      'https://www.microsoft.com/software-download/windows11')
    const downloadResponse = JSON.parse(downloadText) as MicrosoftDownloadResponse
    if (downloadResponse.Errors && downloadResponse.Errors.length > 0) {
      throw new Error(downloadResponse.Errors[0].Value)
    }
    const option = downloadResponse.ProductDownloadOptions?.find(
      (item: MicrosoftDownloadOption) => item.Uri.includes('.iso'))
    if (!option?.Uri) {
      throw new Error('微软未返回可用的 ISO 下载地址')
    }
    return option.Uri
  }

  static async download(
    context: common.UIAbilityContext,
    onProgress: (progress: WindowsIsoProgress) => void
  ): Promise<string> {
    if (await fs.access(ISO_PATH)) {
      const existing = await fs.stat(ISO_PATH)
      // An ISO smaller than 1 GiB is incomplete, not a reusable Windows image.
      if (existing.size > 1024 * 1024 * 1024) {
        onProgress({ stage: '检测到已下载的 Windows 11 ISO', receivedBytes: existing.size, totalBytes: existing.size })
        return ISO_PATH
      }
      await fs.unlink(ISO_PATH)
    }

    if (!await fs.access(ISO_DIR)) {
      await fs.mkdir(ISO_DIR)
    }
    const url = await WindowsIsoDownloader.resolveOfficialUrl(onProgress)
    onProgress({ stage: '开始下载 Windows 11 ARM64 ISO（约 5–8 GB）…', receivedBytes: 0, totalBytes: 0 })

    const config: request.DownloadConfig = {
      url,
      filePath: ISO_PATH,
      title: 'Windows 11 ARM64 ISO',
      description: 'Aetherium 正在从微软官方下载安装镜像',
      network: request.NETWORK_MOBILE | request.NETWORK_WIFI,
      enableMetered: true,
      enableRoaming: false,
      overwrite: true
    }
    const task = await request.downloadFile(context, config)
    await new Promise<void>((resolve, reject) => {
      task.on('progress', (receivedSize: number, totalSize: number) => {
        onProgress({ stage: '正在从微软官方下载 ISO', receivedBytes: receivedSize, totalBytes: totalSize })
      })
      task.on('complete', () => resolve())
      task.on('fail', (error: number) => reject(new Error(`系统下载服务失败，错误码 ${error}`)))
    })

    const result = await fs.stat(ISO_PATH)
    if (result.size <= 1024 * 1024 * 1024) {
      throw new Error('下载文件不完整，请重试')
    }
    hilog.info(DOMAIN, TAG, 'Windows 11 ARM64 ISO downloaded, size=%{public}s', result.size.toString())
    onProgress({ stage: 'Windows 11 ISO 下载完成', receivedBytes: result.size, totalBytes: result.size })
    return ISO_PATH
  }
}
