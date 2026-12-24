"""Devolve para S3 Standard os objetos de raw/ que o lifecycle levou para Glacier IR.

Rodar so depois que o apply em prod tiver removido a regra archive-old-snapshots.
Sem --apply apenas lista o que seria copiado. A leitura do Glacier IR e cobrada
(~US$ 0,03/GB; cerca de US$ 0,70 em 2026-12-24).

A copia muda o LastModified, e o modelo de despesas do dbt usa essa data para
desempatar arquivos da mesma particao. Por isso, quando uma particao tem algum
objeto em Glacier IR, todos os dela sao copiados, do mais antigo para o mais
novo e com intervalo entre eles, preservando a ordem.

Uso: python utils/restore_raw_standard.py <bucket> [--apply]
"""

import argparse
import itertools
import time

import boto3


def partition(obj):
    return obj["Key"].rsplit("/", 1)[0]


def plan(s3, bucket):
    pages = s3.get_paginator("list_objects_v2").paginate(Bucket=bucket, Prefix="raw/")
    objects = [obj for page in pages for obj in page.get("Contents", [])]
    for _, group in itertools.groupby(sorted(objects, key=partition), key=partition):
        files = sorted(group, key=lambda obj: obj["LastModified"])
        if any(obj["StorageClass"] == "GLACIER_IR" for obj in files):
            yield files


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("bucket")
    parser.add_argument("--apply", action="store_true", help="copia de fato")
    args = parser.parse_args()

    s3 = boto3.client("s3")
    partitions = list(plan(s3, args.bucket))
    objects = [obj for files in partitions for obj in files]
    size_gb = sum(obj["Size"] for obj in objects) / 1e9
    print(f"{len(objects)} objetos em {len(partitions)} particoes, {size_gb:.2f} GB")

    if not args.apply:
        print("Simulacao. Use --apply para copiar.")
        return

    for files in partitions:
        for position, obj in enumerate(files):
            if position:
                time.sleep(1.1)  # LastModified tem resolucao de 1 segundo
            # copy_object aceita ate 5 GB e preserva os metadados
            s3.copy_object(
                Bucket=args.bucket,
                Key=obj["Key"],
                CopySource={"Bucket": args.bucket, "Key": obj["Key"]},
                StorageClass="STANDARD",
                MetadataDirective="COPY",
            )
            print(f"restaurado: {obj['Key']}")


if __name__ == "__main__":
    main()
