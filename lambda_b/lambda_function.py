import boto3
import csv
import os
import logging
import json
import uuid

# Setup logging
logger = logging.getLogger()
logger.setLevel(logging.INFO)

# AWS clients
s3 = boto3.client('s3')
dynamodb = boto3.resource('dynamodb')

def handler(event, context):
    table_name = 'data_table21'
    table = dynamodb.Table(table_name)

    for record in event.get('Records', []):
        try:
            # Parse SQS message body
            message_body = record.get('body')
            if not message_body:
                logger.warning("Empty SQS message body")
                continue

            message = json.loads(message_body)

            # Handle nested SNS message if needed
            if 'Message' in message:
                message = json.loads(message['Message'])

            bucket_name = message.get('bucket')
            object_key = message.get('key')

            if not bucket_name or not object_key:
                logger.warning("Missing bucket or key in message")
                continue

            # Only process .csv files
            if not object_key.lower().endswith('.csv'):
                logger.info(f"Skipping non-CSV file: {object_key}")
                continue

            local_path = f"/tmp/{os.path.basename(object_key)}"

            # Download file from S3
            s3.download_file(bucket_name, object_key, local_path)
            logger.info(f"Downloaded {object_key} from {bucket_name} to {local_path}")

            # Read and insert CSV rows into DynamoDB
            with open(local_path, mode='r', encoding='utf-8-sig') as file:
                reader = csv.DictReader(file)
                with table.batch_writer() as batch:
                    for row in reader:
                        # Normalize keys and ensure 'id' exists
                        row = {k.strip(): v for k, v in row.items()}
                        if 'id' not in row:
                            row['id'] = row.pop('number', str(uuid.uuid4()))
                        logger.info(f"Inserting row: {row}")
                        batch.put_item(Item=row)

            logger.info(f"Successfully processed {object_key}")

        except Exception as e:
            logger.error(f"Error processing record: {str(e)}")
            raise e  # Re-raise to trigger DLQ if configured