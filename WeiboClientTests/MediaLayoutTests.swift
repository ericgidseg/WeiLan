import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import WeiboClient

@Suite("Proportional Media & Video Layout")
struct MediaLayoutTests {

    @Test
    func parsesPicDimensionsFromGeoAndPicInfos() throws {
        let json = try JSONValue.decode(from: Data("""
        {
            "idstr": "80001",
            "text": "带尺寸的图片",
            "pics": [
                {
                    "url": "https://wx1.sinaimg.cn/orj360/a.jpg",
                    "geo": { "width": 720, "height": 1280 },
                    "large": {
                        "url": "https://wx1.sinaimg.cn/large/a.jpg",
                        "geo": { "width": 1080, "height": 1920 }
                    }
                },
                {
                    "url": "https://wx1.sinaimg.cn/orj360/b.jpg",
                    "geo": { "width": "1600", "height": "900" }
                }
            ],
            "user": { "idstr": "1", "screen_name": "u" }
        }
        """.utf8))
        let post = try #require(WeiboPost(json: json))
        #expect(post.pics.count == 2)
        #expect(post.pics[0].width == 1080)
        #expect(post.pics[0].height == 1920)
        #expect(abs((post.pics[0].aspectRatio ?? 0) - (9.0 / 16.0)) < 0.001)
        #expect(post.pics[1].width == 1600)
        #expect(post.pics[1].height == 900)
        #expect(abs((post.pics[1].aspectRatio ?? 0) - (16.0 / 9.0)) < 0.001)

        // pic_infos 形态尺寸提取
        let infosJSON = try JSONValue.decode(from: Data("""
        {
            "idstr": "80002",
            "text": "pic_infos 尺寸",
            "pic_ids": ["p1"],
            "pic_infos": {
                "p1": {
                    "bmiddle": { "url": "https://wx1.sinaimg.cn/bmiddle/p1.jpg", "width": 440, "height": 586 },
                    "original": { "url": "https://wx1.sinaimg.cn/original/p1.jpg", "width": 1200, "height": 1600 }
                }
            },
            "user": { "idstr": "1", "screen_name": "u" }
        }
        """.utf8))
        let infoPost = try #require(WeiboPost(json: infosJSON))
        #expect(infoPost.pics.first?.width == 1200)
        #expect(infoPost.pics.first?.height == 1600)
        #expect(abs((infoPost.pics.first?.aspectRatio ?? 0) - 0.75) < 0.001)
    }

    @Test
    func parsesVideoAspectRatioFromMetaPagePicAndOrientation() throws {
        // 1. playback_list.meta 精确像素尺寸
        let metaPost = try #require(WeiboPost(json: JSONValue.decode(from: Data("""
        {
            "idstr": "80101",
            "text": "竖屏视频",
            "user": { "idstr": "1", "screen_name": "u" },
            "page_info": {
                "type": "video",
                "page_pic": { "url": "https://wx1.sinaimg.cn/v.jpg" },
                "media_info": {
                    "mp4_hd_url": "https://f.video.weibocdn.com/v.mp4",
                    "playback_list": [
                        { "meta": { "width": 720, "height": 1280 } }
                    ]
                }
            }
        }
        """.utf8))))
        #expect(abs((metaPost.videoAspectRatio ?? 0) - (9.0 / 16.0)) < 0.001)

        // 2. page_pic 尺寸兜底
        let picPost = try #require(WeiboPost(json: JSONValue.decode(from: Data("""
        {
            "idstr": "80102",
            "text": "方屏视频",
            "user": { "idstr": "1", "screen_name": "u" },
            "page_info": {
                "type": "video",
                "page_pic": { "url": "https://wx1.sinaimg.cn/sq.jpg", "width": 720, "height": 720 },
                "media_info": { "stream_url": "https://f.video.weibocdn.com/sq.mp4" }
            }
        }
        """.utf8))))
        #expect(abs((picPost.videoAspectRatio ?? 0) - 1.0) < 0.001)

        // 3. video_orientation 兜底
        let orientPost = try #require(WeiboPost(json: JSONValue.decode(from: Data("""
        {
            "idstr": "80103",
            "text": "方向兜底",
            "user": { "idstr": "1", "screen_name": "u" },
            "page_info": {
                "type": "video",
                "page_pic": { "url": "https://wx1.sinaimg.cn/v2.jpg" },
                "media_info": {
                    "stream_url": "https://f.video.weibocdn.com/v2.mp4",
                    "video_orientation": "vertical"
                }
            }
        }
        """.utf8))))
        #expect(abs((orientPost.videoAspectRatio ?? 0) - (9.0 / 16.0)) < 0.001)
    }

    @Test
    func singleImagePreservesNaturalAspectAndMonotonicWidth() {
        let portrait916 = WLMediaLayout.singleImage(ratio: 9.0 / 16.0, context: .feed)
        let portrait34 = WLMediaLayout.singleImage(ratio: 3.0 / 4.0, context: .feed)
        let square = WLMediaLayout.singleImage(ratio: 1.0, context: .feed)
        let landscape169 = WLMediaLayout.singleImage(ratio: 16.0 / 9.0, context: .feed)

        #expect(abs(portrait916.aspectRatio - (9.0 / 16.0)) < 0.001)
        #expect(abs(portrait34.aspectRatio - 0.75) < 0.001)
        #expect(abs(square.aspectRatio - 1.0) < 0.001)
        #expect(abs(landscape169.aspectRatio - (16.0 / 9.0)) < 0.001)

        // 宽度随比例平滑递增，不会出现突变或倒挂
        #expect(portrait916.maxWidth < portrait34.maxWidth)
        #expect(portrait34.maxWidth < square.maxWidth)
        #expect(square.maxWidth < landscape169.maxWidth)
        #expect(!portrait916.isLongImage)
        #expect(portrait916.cropAlignment == .center)
    }

    @Test
    func longImageAndWidePanoramaDetection() {
        let longImg = WLMediaLayout.singleImage(ratio: 1.0 / 4.0, context: .feed)
        #expect(longImg.isLongImage == true)
        #expect(longImg.cropAlignment == .top)
        #expect(abs(longImg.aspectRatio - (9.0 / 16.0)) < 0.001)

        let pano = WLMediaLayout.singleImage(ratio: 3.2, context: .feed)
        #expect(pano.isWidePanorama == true)
        #expect(pano.isLongImage == false)
        #expect(abs(pano.aspectRatio - 2.20) < 0.001)
    }

    @Test
    func videoLayoutAdaptsBetweenVerticalAndHorizontal() {
        let vertical = WLMediaLayout.video(ratio: 9.0 / 16.0, context: .feed)
        let horizontal = WLMediaLayout.video(ratio: 16.0 / 9.0, context: .feed)
        let fallback = WLMediaLayout.video(ratio: nil, context: .feed)

        #expect(abs(vertical.aspectRatio - (9.0 / 16.0)) < 0.001)
        #expect(vertical.maxWidth < 210) // 竖屏视频限制宽幅，不撑爆整屏
        #expect(abs(horizontal.aspectRatio - (16.0 / 9.0)) < 0.001)
        #expect(horizontal.maxWidth > 400) // 横屏视频自然铺满信息流列宽
        #expect(abs(fallback.aspectRatio - (16.0 / 9.0)) < 0.001)
    }

    @Test
    func multiImageGridAdaptsTileAspectCleanly() {
        // 2 张竖图双拼 → 竖向格比
        #expect(abs(WLMediaLayout.gridTileAspect(count: 2, knownRatios: [0.6, 0.75]) - 0.78) < 0.001)
        // 2 张横图双拼 → 横向格比
        #expect(abs(WLMediaLayout.gridTileAspect(count: 2, knownRatios: [1.78, 1.5]) - 1.25) < 0.001)
        // 3 张全竖图 → 0.82
        #expect(abs(WLMediaLayout.gridTileAspect(count: 3, knownRatios: [0.75, 0.75, 0.75]) - 0.82) < 0.001)
        // 3 张全横图 → 1.12
        #expect(abs(WLMediaLayout.gridTileAspect(count: 3, knownRatios: [1.5, 1.5, 1.5]) - 1.12) < 0.001)
        // 3 张混排 → 1.0
        #expect(abs(WLMediaLayout.gridTileAspect(count: 3, knownRatios: [0.75, 1.5, 1.0]) - 1.0) < 0.001)
        // 4 张横图 → 1.25
        #expect(abs(WLMediaLayout.gridTileAspect(count: 4, knownRatios: [1.78, 1.78, 1.78, 1.78]) - 1.25) < 0.001)
        // 5~9 张始终保持 1:1
        #expect(abs(WLMediaLayout.gridTileAspect(count: 6, knownRatios: [0.5, 0.5, 0.5, 0.5, 0.5, 0.5]) - 1.0) < 0.001)
        #expect(abs(WLMediaLayout.gridTileAspect(count: 9, knownRatios: Array(repeating: 1.78, count: 9)) - 1.0) < 0.001)
    }
}
