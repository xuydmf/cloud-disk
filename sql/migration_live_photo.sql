-- Live Photo 配对字段（MySQL 8.0+）
-- 应用启动时 SchemaInitializer 会幂等检查并补齐；独立部署也可手工执行本迁移。

ALTER TABLE file_info
    ADD COLUMN media_key VARCHAR(255) DEFAULT NULL COMMENT '媒体资产键，用于 Live Photo 配对';

ALTER TABLE file_info
    ADD COLUMN paired_file_id BIGINT DEFAULT NULL COMMENT '配对媒体文件 ID，照片与 MOV 互指';

ALTER TABLE file_info
    ADD KEY idx_media_key (media_key, file_type, deleted);
