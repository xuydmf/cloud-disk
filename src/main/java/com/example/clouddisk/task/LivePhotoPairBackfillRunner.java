package com.example.clouddisk.task;

import com.example.clouddisk.common.FileType;
import com.example.clouddisk.entity.FileInfo;
import com.example.clouddisk.mapper.FileInfoMapper;
import lombok.extern.slf4j.Slf4j;
import org.springframework.boot.CommandLineRunner;
import org.springframework.core.annotation.Order;
import org.springframework.stereotype.Component;

import java.time.Duration;
import java.time.LocalDateTime;
import java.util.List;

/**
 * 启动后为迁移前的同名照片和 MOV 做一次有限批量回填。
 *
 * <p>SchemaInitializer 先补齐 media_key，本任务再按主键游标扫描未配对记录，
 * 不把整个文件表一次性读入内存；每次最多处理 2000 条，避免大库启动被回填拖住。</p>
 */
@Slf4j
@Component
@Order(2)
public class LivePhotoPairBackfillRunner implements CommandLineRunner {

    private static final int BATCH_SIZE = 200;
    private static final int MAX_SCAN = 2000;

    private final FileInfoMapper fileInfoMapper;

    public LivePhotoPairBackfillRunner(FileInfoMapper fileInfoMapper) {
        this.fileInfoMapper = fileInfoMapper;
    }

    @Override
    public void run(String... args) {
        long afterId = 0L;
        int scanned = 0;
        int paired = 0;
        try {
            while (scanned < MAX_SCAN) {
                int limit = Math.min(BATCH_SIZE, MAX_SCAN - scanned);
                List<FileInfo> rows = fileInfoMapper.selectLivePairCandidates(afterId, limit);
                if (rows.isEmpty()) {
                    break;
                }
                for (FileInfo row : rows) {
                    if (row.getId() != null) {
                        afterId = Math.max(afterId, row.getId());
                    }
                    scanned++;
                    if (!isCandidate(row)) {
                        continue;
                    }
                    String otherType = FileType.IMAGE.name().equals(row.getFileType())
                            ? FileType.VIDEO.name() : FileType.IMAGE.name();
                    FileInfo other = fileInfoMapper.selectUnpairedByMediaKeyAndType(
                            row.getMediaKey(), otherType, row.getId());
                    if (other == null || !isCandidate(other)
                            || !capturedTimesClose(row.getCapturedTime(), other.getCapturedTime())) {
                        continue;
                    }
                    int first = fileInfoMapper.linkPairedFile(row.getId(), other.getId());
                    if (first == 0) {
                        continue;
                    }
                    int second = fileInfoMapper.linkPairedFile(other.getId(), row.getId());
                    if (second == 0) {
                        fileInfoMapper.unlinkPairedFile(row.getId(), other.getId());
                    } else {
                        paired++;
                    }
                }
                if (rows.size() < limit) {
                    break;
                }
            }
            if (paired > 0 || scanned > 0) {
                log.info("Live Photo 历史配对回填完成：扫描 {} 条，建立 {} 对", scanned, paired);
            }
        } catch (Exception e) {
            // 回填失败不能阻断应用启动；新上传仍会在登记时实时配对。
            log.warn("Live Photo 历史配对回填失败：{}", e.getMessage());
        }
    }

    private boolean isCandidate(FileInfo info) {
        if (info == null || info.getMediaKey() == null || info.getFileName() == null) {
            return false;
        }
        String ext = extension(info.getFileName());
        if (FileType.VIDEO.name().equals(info.getFileType())) {
            return ".mov".equals(ext);
        }
        return FileType.IMAGE.name().equals(info.getFileType()) && isPhotoExt(ext);
    }

    private boolean isPhotoExt(String ext) {
        return ".jpg".equals(ext) || ".jpeg".equals(ext)
                || ".heic".equals(ext) || ".heif".equals(ext);
    }

    private String extension(String name) {
        int dot = name.lastIndexOf('.');
        return dot < 0 ? "" : name.substring(dot).toLowerCase();
    }

    private boolean capturedTimesClose(LocalDateTime a, LocalDateTime b) {
        return a == null || b == null
                || Math.abs(Duration.between(a, b).getSeconds()) <= 10;
    }
}
